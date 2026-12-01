require 'test_helper'

class SqlFormatterTest < ActiveSupport::TestCase
  SQL = "SELECT /*+ INDEX(e) */ e.empno, e.ename, d.dname, EXTRACT(YEAR FROM e.hiredate) Year, CASE WHEN e.sal > 1000 THEN 'high' WHEN e.sal > 500 THEN 'medium' ELSE 'low' END Category, \
ROW_NUMBER() OVER (PARTITION BY e.deptno ORDER BY e.sal) rn FROM emp e LEFT OUTER JOIN dept d ON d.deptno = e.deptno JOIN salgrade s ON e.sal BETWEEN s.losal AND s.hisal \
WHERE e.job = 'SELECT FROM WHERE' AND e.deptno IN (SELECT deptno FROM dept WHERE loc = 'DALLAS' AND dname LIKE 'R%') AND e.comm IS NULL AND e.mgr IS NOT NULL GROUP BY e.empno ORDER BY 1"

  def format(sql, window_width = 1500)
    SqlFormatter.format(sql, window_width)
  end

  # Formatting must not change the content except whitespace
  def assert_same_content(sql, formatted)
    assert_equal sql.gsub(/\s+/, ''), formatted.delete_prefix(SqlFormatter::HEADER).gsub(/\s+/, '')
  end

  test "not formatted" do
    assert_nil format(nil)
    assert_equal 'SELECT * FROM dual', format('SELECT * FROM dual')
    multi_line = "SELECT * \nFROM dual WHERE #{'x = 1 AND ' * 20} y = 1"
    assert_equal multi_line, format(multi_line)
  end

  test "sections on new lines" do
    formatted = format(SQL)
    assert_same_content(SQL, formatted)
    lines = formatted.lines.map(&:rstrip)
    assert_equal SqlFormatter::HEADER.rstrip, lines[0]
    assert lines.include?('FROM emp e'),                                      formatted
    assert lines.include?('LEFT OUTER JOIN dept d ON d.deptno = e.deptno'),   formatted
    assert lines.include?('JOIN salgrade s ON e.sal BETWEEN s.losal AND s.hisal'), formatted
    assert lines.include?('    CASE'),                                        formatted
    assert lines.include?("        WHEN e.sal > 1000 THEN 'high'"),          formatted
    assert lines.include?("        ELSE 'low' END Category,"),               formatted
    assert lines.include?('    SELECT deptno'),                               'Subquery indented by depth'
    assert lines.include?('    FROM dept'),                                   formatted
    assert lines.include?('   )'),                                            'Closing parenthesis of subquery on new line, 1 char less indented than SELECT'
    assert lines.include?('AND e.comm IS NULL AND e.mgr IS NOT NULL'),        'Condition after subquery on new line aligned with WHERE'
    assert lines.include?('GROUP BY e.empno'),                                formatted
    assert lines.include?('ORDER BY 1'),                                      formatted
    assert formatted["WHERE e.job = 'SELECT FROM WHERE'"],                    'Keywords in literals are ignored'
    assert formatted['EXTRACT(YEAR FROM e.hiredate)'],                        'FROM outside of query is ignored'
    assert formatted['OVER (PARTITION BY e.deptno ORDER BY e.sal)'],          'ORDER BY outside of query is ignored'
  end

  test "WITH clause" do
    sql = "WITH a AS (SELECT x, y FROM t1 WHERE z = 1), b AS (SELECT x FROM t2 UNION ALL SELECT x FROM t3) SELECT a.x, b.x FROM a JOIN b ON b.x = a.x WHERE a.y > 10"
    formatted = format(sql)
    assert_same_content(sql, formatted)
    assert_equal "#{SqlFormatter::HEADER}WITH a AS (
    SELECT x, y
    FROM t1
    WHERE z = 1
   ),
b AS (
    SELECT x
    FROM t2
    UNION ALL
    SELECT x
    FROM t3
   )
SELECT a.x, b.x
FROM a
JOIN b ON b.x = a.x
WHERE a.y > 10", formatted
  end

  test "maximum line length" do
    sql = "SELECT #{(1..60).map { |i| "column_#{i}" }.join(', ')} FROM t WHERE #{(1..30).map { |i| "c#{i} = 'value #{i}'" }.join(' AND ')}"
    { 300 => 80, 1500 => 100, 3000 => 200 }.each do |window_width, max_length|
      formatted = format(sql, window_width)
      assert_same_content(sql, formatted)
      formatted.lines.each { |l| assert l.rstrip.length <= max_length, "Line longer than #{max_length} for window width #{window_width}: #{l}" }
      assert formatted.lines.any? { |l| l.rstrip.length > max_length - 20 }, "Lines should be filled up to #{max_length}"
    end
    and_lines = format(sql, 1500).lines.select { |l| l.strip.start_with?('AND ') }
    assert and_lines.count > 3, 'Wrap conditions before AND'
    assert and_lines.all? { |l| l.start_with?('AND ') }, 'Wrapped conditions aligned with WHERE'
  end

  test "maximum line length for nested parentheses" do
    sql = "SELECT a, b FROM t WHERE ((t.x = :1) AND (#{'(' * 300}UPPER(t.c) LIKE :2 #{(3..302).map { |i| "OR UPPER(t.c) LIKE :#{i} )" }.join(' ')}) AND (t.y(+) = :303))"
    { 300 => 80, 1500 => 100 }.each do |window_width, max_length|
      formatted = format(sql, window_width)
      assert_same_content(sql, formatted)
      formatted.lines.each { |l| assert l.rstrip.length <= max_length, "Line longer than #{max_length} for window width #{window_width}: #{l}" }
      assert formatted['t.y(+)'], 'Outer join operator not split'
    end

    deep_subquery = "SELECT a FROM t WHERE #{'x IN (SELECT a FROM t WHERE ' * 40} a = 1 #{')' * 40}"
    formatted = format(deep_subquery, 1500)
    assert_same_content(deep_subquery, formatted)
    formatted.lines.each { |l| assert l.rstrip.length <= 100, "Line longer than 100 for deeply nested subqueries: #{l}" }
  end

  test "literals and comments are not split" do
    literal = "'#{'a b ' * 30}'"
    sql = "SELECT #{literal} x, q'[it's ( FROM ]' y, \"Quoted ( Name\" FROM t WHERE c = 1 /* comment ( WHERE */ AND d = 2"
    formatted = format(sql, 300)
    assert_same_content(sql, formatted)
    assert formatted[literal],                  'Long literal not split'
    assert formatted["q'[it's ( FROM ]'"],      'Q-quoted literal not split'
    assert formatted['"Quoted ( Name"'],        'Quoted identifier not split'
    assert formatted['/* comment ( WHERE */'],  'Comment not split'
  end

  test "large SQL" do
    sql = "SELECT * FROM t WHERE #{(1..10000).map { |i| "c#{i} = #{i}" }.join(' AND ')}"
    started = Time.now
    assert_same_content(sql, format(sql))
    assert Time.now - started < 10, "Formatting of large SQL takes too long: #{Time.now - started} seconds"
  end
end
