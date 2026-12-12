# encoding: utf-8
require 'test_helper'

class SqlJoinGraphTest < ActiveSupport::TestCase
  SQL = "
    WITH cte AS (SELECT deptno, MAX(sal) m FROM scott.emp GROUP BY deptno)
    SELECT e.ename, d.dname, v.cnt
    FROM   emp e
    JOIN   dept d ON (d.deptno = e.deptno AND d.loc = 'X')
    LEFT OUTER JOIN (SELECT b.deptno, COUNT(*) cnt FROM bonus b WHERE b.comm > 0 GROUP BY b.deptno) v ON v.deptno = d.deptno
    , cte c, salgrade s
    WHERE  ((e.sal > :min_sal AND c.deptno = e.deptno))
    AND    e.sal BETWEEN s.losal AND s.hisal
    AND    s.grade(+) = 1
    AND    (e.job = 'CLERK' OR d.dname = 'SALES')
    AND    e.comm = e.sal
    AND    EXISTS (SELECT 1 FROM sys.audit_log a WHERE a.empno = e.empno)
    UNION ALL
    SELECT x, y, z FROM t1 WHERE (x = 5)"

  # Text of the label of the node with the given title
  def node_label(dot, title)
    dot.lines.find { |l| l["<B>#{title}</B>"] && l['[label=<'] }
  end

  test "build join graph" do
    result = SqlJoinGraph.build(SQL)
    dot = result[:dot]
    assert_equal [], result[:syntax_errors]
    assert dot['<B>WITH cte</B>>'],                                     'CTE cluster'
    assert dot['<B>Inline view v</B>'],                                 'Inline view cluster'
    assert dot['<B>Subquery in WHERE</B>'],                             'Subquery cluster'

    emp = node_label(dot, 'emp')
    assert emp['>sal&#160;&#160;<FONT COLOR="#1f4e9c">&gt; :min_sal</FONT>'], "Filter at attribute without parentheses: #{emp}"
    assert emp['comm = sal'],                                           "Filter with multiple attributes of one table: #{emp}"
    assert node_label(dot, 'dept')['= &#39;X&#39; (ON)'],              'Filter from ON clause'
    assert node_label(dot, 'salgrade')['>grade&#160;'],                 'Attribute with outer join marker (+)'
    assert node_label(dot, 't1')['>x&#160;&#160;<FONT COLOR="#1f4e9c">= 5</FONT>'], 'Unqualified filter for single table'

    assert_match(/n\d+:a\d+ -> n\d+:a\d+ \[label="=" tooltip="="\]/, dot,              'Join between attributes')
    assert_match(/n\d+:a\d+ -> n\d+:a\d+ \[label="=" tooltip="=" style=dashed (tail|head)label="\(\+\)"/, dot, 'Outer join between attributes')
    assert dot['label="e.sal BETWEEN s.losal AND s.hisal"'],            'BETWEEN must not be split at its AND'
    assert dot['label="e.job = \'CLERK\' OR d.dname = \'SALES\'"'],     'Parentheses around OR removed'
    assert dot['label="EXISTS (…)"'],                                   'Link from subquery'
  end

  test "tables linked to object description" do
    result  = SqlJoinGraph.build(SQL)
    objects = result[:objects].map { |o| [o[:owner], o[:name]] }
    assert objects.include?([nil, 'EMP']),                              "Unqualified table: #{objects}"
    assert objects.include?(['SYS', 'AUDIT_LOG']),                      "Qualified table: #{objects}"
    assert objects.include?(['SCOTT', 'EMP']),                          "Qualified table in CTE: #{objects}"
    assert !objects.include?([nil, 'CTE']),                             'Usage of CTE is not linked'
    result[:objects].each { |o| assert result[:dot]["HREF=\"##{o[:id]}\""], "HREF for #{o}" }
    assert result[:dot]["<FONT COLOR=\"#{SqlJoinGraph::LINK_COLOR}\"><B>"],   'Linked table names colored as link'

    objects = SqlJoinGraph.build('SELECT * FROM "SYS"."USER$" u, remote_tab@db_link r WHERE r.x = u.x')[:objects].map { |o| [o[:owner], o[:name]] }
    assert_equal [['SYS', 'USER$']], objects,                           'Quoted names normalized, DB link not linked'
  end

  # Edges between tables as "from -> to (+)-marks", e.g. "a -> b head" for (+) at the end of b
  def outer_join_marks(sql)
    dot   = SqlJoinGraph.build(sql)[:dot]
    names = {}
    dot.scan(/(n\d+) \[label=<.*?<B>([^<]+)<\/B>/) { |id, name| names[id] = name }
    dot.scan(/^  (n\d+)(?::a\d+)? -> (n\d+)(?::a\d+)? \[(.*)\];/).map do |from, to, attribs|
      marks = %w[tail head].select { |side| attribs["#{side}label=\"(+)\""] }
      "#{names[from] || 'condition'} -> #{names[to] || 'condition'}#{" #{marks.join(' ')}" unless marks.empty?}"
    end.sort
  end

  test "outer join marked with (+) at the optional side" do
    assert_equal ['b -> a tail', 'c -> b', 'd -> a head', 'e -> a tail head'],
                 outer_join_marks("SELECT * FROM a LEFT OUTER JOIN b JOIN c ON c.id = b.id ON b.id = a.id RIGHT JOIN d ON d.x = a.x FULL OUTER JOIN e ON e.y = a.y")
    assert_equal ['a -> b head', 'a -> condition', 'b -> condition tail'],
                 outer_join_marks("SELECT * FROM a, b WHERE a.id = b.id(+) AND b.y(+) || 'x' = a.z")
    assert_equal ['a -> b head'], outer_join_marks("SELECT * FROM a x LEFT JOIN b y USING (id)")
    assert_equal ['a -> b tail'], outer_join_marks("SELECT * FROM a x RIGHT JOIN b y USING (id)")
  end

  test "merge inline views into outer query block" do
    dot = SqlJoinGraph.build("SELECT o.id FROM orders o
                              JOIN (/* View SCOTT.V_CUST */ SELECT c.id cust_id, a.city FROM customer c JOIN address a ON a.id = c.addr_id WHERE c.active = 1) v ON v.cust_id = o.cust_id
                              WHERE v.city = 'X'")[:dot]
    assert_nil dot['Inline view'],                                      "Merged inline view has no own cluster: #{dot}"
    assert_match(/n\d+:a\d+ -> n\d+:a\d+ \[label="="/, dot,                'Join edges')
    customer = node_label(dot, 'customer')
    assert customer['tooltip="Merged from view SCOTT.V_CUST into the outer query block (view inlining)"'], "Node tooltip with view name: #{customer}"
    assert customer['TITLE="Show description of CUSTOMER"'],           "Link only with description hint: #{customer}"
    assert customer['>id</TD>'] || customer['>id<'],                    "Join column of inline view mapped to table column: #{customer}"
    assert node_label(dot, 'address')['= &#39;X&#39;'],                 'Filter on inline view column moved to table column'
    assert dot['active = 1'] || dot['= 1'],                             'Filter inside inline view kept'
    assert_equal 1, dot.scan('subgraph cluster_').count,                'Only the main query block remains'

    # Nested views: tooltip shows the whole chain
    dot = SqlJoinGraph.build("SELECT o.id FROM orders o
                              JOIN (/* View S.V1 */ SELECT c.id cust_id, a.city FROM customer c JOIN (/* View S.V2 */ SELECT * FROM address) a ON a.id = c.addr_id) v ON v.cust_id = o.cust_id")[:dot]
    assert node_label(dot, 'address')['tooltip="Merged from view S.V2 into the outer query block (view inlining)\\nMerged from view S.V1'], 'Chain of nested views'
    assert_equal 1, dot.scan('subgraph cluster_').count,                'Nested views merged'

    # Quoted column names in view text: filter is shown only once without leading column
    dot = SqlJoinGraph.build("SELECT SQL_ID FROM (/* View SYS.V_$SQL */ select \"SQL_ID\",\"SQL_TEXT\" from v$sql) v$sql WHERE SQL_Text LIKE '%seg$%'")[:dot]
    assert_equal 1, dot.scan('LIKE &#39;%seg$%&#39;').count,          "Filter only once: #{dot}"
    assert dot['SQL_TEXT&#160;&#160;<FONT COLOR="#1f4e9c">LIKE'],      "Filter without leading column: #{dot}"

    # Merging switched off
    dot = SqlJoinGraph.build("SELECT o.id FROM orders o JOIN (SELECT c.id cust_id FROM customer c) v ON v.cust_id = o.cust_id", merge_inline_views: false)[:dot]
    assert dot['<B>Inline view v</B>'],                                 'Inline view not merged if switched off'

    # Not merged: aggregation, column as expression
    dot = SqlJoinGraph.build("SELECT * FROM t JOIN (SELECT x, COUNT(*) c FROM u GROUP BY x) v ON v.x = t.x")[:dot]
    assert dot['<B>Inline view v</B>'],                                 'Inline view with GROUP BY not merged'
    dot = SqlJoinGraph.build("SELECT * FROM t JOIN (SELECT u.x + 1 y FROM u) v ON v.y = t.x")[:dot]
    assert dot['<B>Inline view v</B>'],                                 'Inline view with expression column not merged'
    dot = SqlJoinGraph.build("SELECT * FROM t JOIN (/* View A.B */ SELECT x, COUNT(*) c FROM u GROUP BY x) v ON v.x = t.x")[:dot]
    assert dot['view A.B'],                                             'Name of not merged view shown'
  end

  test "deeply nested parse tree without stack overflow" do
    n   = 2000
    sql = "SELECT #{(1..n).map { |i| "t.c#{i}" }.join(' || ')} FROM t JOIN u ON u.id = t.id WHERE #{(1..n).map { |i| "t.x#{i} = #{i}" }.join(' AND ')}"
    dot = SqlJoinGraph.build(sql)[:dot]
    assert node_label(dot, 't')["x#{n}"],                               'Last filter of long condition'
  end

  test "num rows below table name" do
    passed = nil
    dot = SqlJoinGraph.build(SQL) do |objects|
      passed = objects
      { objects.find { |o| o[:owner].nil? && o[:name] == 'EMP' }[:id] => { num_rows: '1.234', last_analyzed: '01.12.2026 10:00:00' } }
    end[:dot]
    assert passed.map { |o| o[:name] }.include?('DEPT'),                 "Objects passed to block: #{passed}"
    assert node_label(dot, 'emp')['Num. rows: 1.234'],                  'Num. rows of table'
    assert node_label(dot, 'emp')['TOOLTIP="Number of rows of table at last analyze date 01.12.2026 10:00:00"'], 'Tooltip with last analyzed'
    assert_nil node_label(dot, 'dept')['Num. rows'],                    'No num. rows without value'
    assert_nil SqlJoinGraph.build(SQL)[:dot]['Num. rows'],              'No num. rows without block'
  end

  test "build join graph for DML statements" do
    dot = SqlJoinGraph.build("UPDATE ship_order_asgmt SET id_loading = :1, ts_upd = SYSDATE
                              WHERE id_order IN (SELECT id_ref_3 FROM pa_package WHERE id_site = :3 AND stat <= '70') AND id_site = :5")[:dot]
    assert dot['<B>UPDATE</B>'],                                        'UPDATE cluster'
    assert node_label(dot, 'ship_order_asgmt')['>id_site&#160;&#160;<FONT COLOR="#1f4e9c">= :5</FONT>'], 'Filter at target table of UPDATE'
    assert node_label(dot, 'pa_package')['>stat&#160;&#160;<FONT COLOR="#1f4e9c">&lt;= &#39;70&#39;</FONT>'], 'Filter in subquery of UPDATE'
    assert dot['label="id_order IN (…)"'],                             'Link from subquery to target table'

    dot = SqlJoinGraph.build("DELETE FROM t x WHERE x.a = 1 AND EXISTS (SELECT 1 FROM u WHERE u.b = x.b)")[:dot]
    assert dot['<B>DELETE</B>'],                                        'DELETE cluster'
    assert node_label(dot, 't')['&#160;x'],                             'Alias of target table'
    assert_match(/n\d+:a\d+ -> n\d+:a\d+ \[label="=" tooltip="="\]/, dot, 'Join between subquery and target table')

    dot = SqlJoinGraph.build("MERGE INTO t x USING u y ON (x.a = y.a) WHEN MATCHED THEN UPDATE SET x.b = y.b")[:dot]
    assert dot['<B>MERGE</B>'],                                         'MERGE cluster'
    assert_match(/n\d+:a\d+ -> n\d+:a\d+ \[label="=" tooltip="="\]/, dot, 'Join by ON condition of MERGE')

    dot = SqlJoinGraph.build("INSERT INTO t (a) SELECT b FROM u WHERE c = 1")[:dot]
    assert dot['<B>INSERT</B>'],                                        'INSERT cluster'
    assert node_label(dot, 'u')['>c&#160;&#160;<FONT COLOR="#1f4e9c">= 1</FONT>'], 'Filter in query of INSERT'
  end

  test "filters of outer query shown at tables of inline views and WITH clauses" do
    dot = SqlJoinGraph.build("
      WITH w AS (SELECT c.id_site, c.name FROM client c)
      SELECT * FROM (
        SELECT id_site, id_client, typ_process, SUM(qty) qty
        FROM (SELECT q.id_site, q.id_client, NULL typ_process, q.qty FROM im_quantum q WHERE q.qty > 0
              UNION ALL
              SELECT oi.id_site, oi.id_client_art id_client, b.typ_process, oi.qty FROM gi_order_item oi JOIN bps b ON b.id = oi.id
              UNION ALL
              SELECT r.*, ROW_NUMBER() OVER (ORDER BY r.qty) FROM reservation r)
        GROUP BY id_site, id_client, typ_process
      ) v, w
      WHERE v.id_site = :1 AND v.id_client = :2 AND v.typ_process IN (:3, :4) AND v.qty > 5 AND w.name LIKE 'A%'")[:dot]

    quantum = node_label(dot, 'im_quantum')
    assert quantum['>id_site&#160;&#160;<FONT COLOR="#1f4e9c">= :1</FONT>'],    "Filter in first branch of UNION ALL: #{quantum}"
    assert quantum['= :2'],                                    "Filter in first branch of UNION ALL: #{quantum}"
    assert !quantum['typ_process'],                                     "No filter for literal NULL: #{quantum}"
    assert !quantum['&gt; 5'],                                          "No filter for aggregated column: #{quantum}"

    item = node_label(dot, 'gi_order_item')
    assert item['>id_client_art&#160;&#160;<FONT COLOR="#1f4e9c">= :2</FONT>'], "Filter on renamed column: #{item}"
    assert node_label(dot, 'bps')['>typ_process&#160;&#160;<FONT COLOR="#1f4e9c">IN (:3, :4)</FONT>'], 'Filter at joined table'
    assert !node_label(dot, 'reservation')['= :1'],                 'No filter for query block with analytic function'
    assert node_label(dot, 'client')['>name&#160;&#160;<FONT COLOR="#1f4e9c">LIKE &#39;A%&#39;</FONT>'], 'Filter in WITH clause'
  end

  test "branches of set operations grouped in common frame" do
    dot = SqlJoinGraph.build("
      WITH w AS (SELECT a FROM t5 UNION SELECT a FROM t6)
      SELECT * FROM (SELECT a FROM t1 UNION ALL SELECT b FROM t2 MINUS (SELECT c FROM t3 INTERSECT SELECT d FROM t4)) v, w
      WHERE v.a = w.a AND v.a IN (SELECT x FROM t7 UNION ALL SELECT y FROM t8)")[:dot]
    assert dot['label=<<B>WITH w</B><BR/>UNION>'],                      'Frame for set operation in WITH clause'
    assert dot['label=<<B>Inline view v</B><BR/>UNION ALL / MINUS>'],   'Frame for set operation in inline view with mixed operators'
    assert dot['label=<<B>Branch 2: UNION ALL</B>>'],                   'Operator at branch for mixed operators'
    assert dot['label=<<B>Branch 3: MINUS</B><BR/>INTERSECT>'],         'Nested frame for set operation in parentheses'
    assert dot['label=<<B>Subquery in WHERE</B><BR/>UNION ALL>'],       'Frame for set operation in subquery'
    assert dot['label=<<B>Branch 2</B>>'],                              'No operator at branch for UNION only'
    assert !dot['set operation branch'],                                'Branches are numbered instead'

    links = dot.lines.select { |l| l['style=dotted'] }
    assert_equal 3, links.count,                                        "One link per set operation: #{links}"
    assert links.all? { |l| l[/ltail=cluster_s\d+/] },                  "Links start at the frame of the set operation: #{links}"
  end

  test "build join graph for invalid SQL" do
    assert_nothing_raised { SqlJoinGraph.build('SELECT FROM WHERE (((') }
  end
end
