require 'strscan'

# Format a single line SQL text for better readability
# - sections like SELECT, FROM, JOIN, WHERE, GROUP BY, ORDER BY, CASE, WHEN, ELSE, UNION start on a new line
# - lines are indented by the depth of parentheses
# - lines longer than the maximum line length are wrapped preferably before AND / OR, else after comma, else at blank,
#   else before or after a parenthesis, so the maximum line length is respected also for deeply nested parentheses
# - indentation is limited to half of the maximum line length
# - conditions starting with AND / OR on a new line are aligned with their section (WHERE, ON ...)
# String literals, quoted identifiers and comments are never split and do not influence the formatting
class SqlFormatter
  MIN_LENGTH_TO_FORMAT  = 100                                                   # Shorter SQLs are not formatted
  MIN_LINE_LENGTH       = 80                                                    # Minimum for the maximum line length
  CHARS_PER_PIXEL       = 15                                                    # Maximum line length = window width / CHARS_PER_PIXEL
  INDENT                = 4
  HEADER                = "/* single line SQL-text formatted by Panorama */\n"
  QUERY_KEYWORDS        = %w[SELECT UPDATE DELETE INSERT MERGE WITH].freeze    # Start of a query or statement at the current parenthesis depth
  JOIN_PREFIXES         = %w[LEFT RIGHT FULL INNER CROSS OUTER NATURAL].freeze

  Token = Struct.new(:text, :type, :space_before, :depth)                       # type: :word, :string, :quoted, :comment, :line_comment, :punct
  Line  = Struct.new(:tokens, :indent)

  # @param [String] sql_text SQL statement
  # @param [String|Integer] window_width Width of the browser window in pixel
  # @return [String] formatted SQL if it was a single line SQL longer than MIN_LENGTH_TO_FORMAT, else unchanged sql_text
  def self.format(sql_text, window_width)
    return sql_text if sql_text.nil? || sql_text.match?(/[\r\n]/) || sql_text.length <= MIN_LENGTH_TO_FORMAT
    new(window_width).format(sql_text)
  end

  def initialize(window_width)
    @max_line_length = [window_width.to_i / CHARS_PER_PIXEL, MIN_LINE_LENGTH].max
  end

  def format(sql_text)
    lines = []
    logical_lines(tokenize(sql_text)).each { |line| wrap(line, lines) }
    HEADER + lines.join("\n")
  end

  private

  def tokenize(sql_text)
    scanner = StringScanner.new(sql_text)
    tokens  = []
    space   = false
    until scanner.eos?
      if scanner.scan(/\s+/)
        space = true
        next
      end
      text, type =
        if    (t = scanner.scan(%r{/\*.*?\*/}m))            then [t, :comment]
        elsif (t = scanner.scan(/--.*/))                      then [t, :line_comment]
        elsif (t = scanner.scan(/[nN]?[qQ]'\[.*?\]'|[nN]?[qQ]'\(.*?\)'|[nN]?[qQ]'\{.*?\}'|[nN]?[qQ]'<.*?>'|[nN]?[qQ]'(.).*?\1'/m)) then [t, :string]
        elsif (t = scanner.scan(/[nN]?'(?:[^']|'')*'?/))      then [t, :string]
        elsif (t = scanner.scan(/"[^"]*"?/))                  then [t, :quoted]
        elsif (t = scanner.scan(/[\p{L}\p{N}_$#]+/))          then [t, :word]
        else  [scanner.getch, :punct]
        end
      tokens << Token.new(text, type, space && !tokens.empty?, 0)
      space = false
    end
    tokens
  end

  # Split the tokens into lines at the section keywords and compute the indentation of each line
  def logical_lines(tokens)
    lines         = []
    depth         = 0
    query_depths  = {}                                                          # depth => true if a query or statement is active at this depth
    with_depth    = nil                                                         # depth of an active WITH clause
    case_level    = 0
    case_closed   = false                                                       # outermost CASE expression has been closed by END in the current line
    newline_next  = false
    open_lines    = []                                                          # line index for each open parenthesis

    tokens.each_with_index do |t, i|
      closed_query = false
      opened       = nil
      if t.text == ')'
        closed_query = query_depths.delete(depth)
        opened       = open_lines.pop
        depth -= 1 if depth > 0
      end
      t.depth = depth

      word      = t.type == :word ? t.text.upcase : nil
      next_word = next_word(tokens, i, 1)
      new_line  = newline_next
      section   = false                                                         # line starts with a section keyword, no additional indentation
      extra     = nil
      indent    = nil                                                           # absolute indentation of a new line

      # Closing parenthesis of a subquery spanning multiple lines starts a new line, indented one character less than the SELECT of the subquery
      if closed_query && opened && lines.count - 1 > opened
        new_line  = true
        indent    = INDENT * (depth + 1) - 1
      end

      case word
      when 'SELECT'
        new_line = section = true
        with_depth = nil if with_depth == depth                                 # first SELECT after WITH clause at same depth ends the WITH clause
      when 'WITH'
        new_line = section = true
        with_depth = depth
      when 'FROM'
        new_line = section = query_depths[depth] && previous_word(tokens, i) != 'DELETE'
      when 'WHERE'
        new_line = section = query_depths[depth]
      when 'GROUP', 'ORDER'
        new_line = section = query_depths[depth] && next_word == 'BY'
      when 'UNION'
        new_line = section = true
      when 'LEFT', 'RIGHT', 'FULL'
        new_line = section = query_depths[depth] && (next_word == 'JOIN' || (next_word == 'OUTER' && next_word(tokens, i, 2) == 'JOIN'))
      when 'INNER', 'CROSS'
        new_line = section = query_depths[depth] && next_word == 'JOIN'
      when 'JOIN'
        new_line = section = query_depths[depth] && !JOIN_PREFIXES.include?(previous_word(tokens, i))
      when 'CASE'
        new_line  = true
        extra     = INDENT * (case_level + 1)
        case_level += 1
      when 'WHEN', 'ELSE'
        new_line  = true
        extra     = INDENT * (case_level + 1)
      when 'AND', 'OR'
        extra = 0                                                               # condition starting a new line is aligned with its section (WHERE, ON ...)
      when 'END'
        if case_level > 0
          case_level -= 1
          case_closed = case_level == 0
        end
      end
      query_depths[depth] = true if QUERY_KEYWORDS.include?(word)

      if new_line && !lines.empty? && !lines.last.tokens.empty?
        extra ||= section || depth == with_depth ? 0 : INDENT                   # WITH clause elements are not indented
        lines << Line.new([], indent || INDENT * depth + extra)
        case_closed = false
      end
      lines << Line.new([], 0) if lines.empty?                                  # first line is not indented
      lines.last.tokens << t
      open_lines << lines.count - 1 if t.text == '('

      newline_next = t.type == :line_comment ||
                     (t.text == ',' && depth == with_depth) ||                  # next element of WITH clause starts on new line
                     (t.text == ',' && case_closed) ||                          # next element after CASE expression starts on new line
                     (closed_query && %w[AND OR].include?(next_word))           # condition after subquery starts on new line
      depth += 1 if t.text == '('
    end
    lines
  end

  # Add the logical line to lines, wrapped into multiple lines if longer than maximum line length
  def wrap(line, lines)
    tokens = line.tokens
    start  = 0
    indent = [line.indent, @max_line_length / 2].min                            # deeply nested lines must not exceed the maximum line length by indentation
    while start < tokens.count
      stop = fitting_end(tokens, start, indent)
      if stop >= tokens.count
        lines << render(tokens[start..], indent)
        break
      end
      brk = break_position(tokens, start, stop, indent)
      lines << render(tokens[start...brk], indent)
      break if brk >= tokens.count
      indent = if break_priority(tokens, brk) == 1                              # condition is aligned with its section (WHERE, ON ...)
                 [[line.indent, INDENT * tokens[brk].depth].max, @max_line_length / 2].min
               else
                 [[line.indent + INDENT, INDENT * (tokens[brk].depth + 1)].max, @max_line_length / 2].min
               end
      start  = brk
    end
  end

  # @return [Integer] index of the first token that does not fit into the line anymore
  def fitting_end(tokens, start, indent)
    length = indent
    (start...tokens.count).each do |i|
      length += tokens[i].text.length + (i > start && tokens[i].space_before ? 1 : 0)
      return i if length > @max_line_length && i > start
    end
    tokens.count
  end

  # Find the best position to wrap the line before token at position stop
  # @return [Integer] index of the first token of the next line
  def break_position(tokens, start, stop, indent)
    min_length  = (@max_line_length - indent) / 3                               # avoid very short lines
    length      = 0
    candidates  = {}                                                            # priority => latest token index
    (start + 1..stop).each do |j|
      length += tokens[j - 1].text.length + (j - 1 > start && tokens[j - 1].space_before ? 1 : 0)
      priority = break_priority(tokens, j)
      next if priority.nil? || length < min_length
      candidates[priority] = j
    end
    return candidates[candidates.keys.min] unless candidates.empty?

    # No suitable position in the line, use any position before stop, else a position at a parenthesis before stop
    # (e.g. for long sequences of parentheses without blanks), else the next possible position after stop
    pos = (start + 1..stop).to_a.reverse.find { |j| break_priority(tokens, j) }
    pos ||= (start + 1..stop).to_a.reverse.find { |j| parenthesis_break?(tokens, j) }
    pos || (stop + 1...tokens.count).find { |j| break_priority(tokens, j) || parenthesis_break?(tokens, j) } || tokens.count
  end

  # @return [Boolean] true if a line break before token j is allowed because it is next to a parenthesis
  # Outer join operator (+) is not split
  def parenthesis_break?(tokens, j)
    return false if tokens[j].text == '+' && tokens[j - 1].text == '('
    return false if tokens[j].text == ')' && tokens[j - 1].text == '+' && tokens[j - 2]&.text == '('
    %w[( )].include?(tokens[j].text) || %w[( )].include?(tokens[j - 1].text)
  end

  # @return [Integer] priority of a line break before token j, nil if no break allowed
  def break_priority(tokens, j)
    if tokens[j].type == :word && %w[AND OR].include?(tokens[j].text.upcase) && tokens[j].space_before
      1
    elsif tokens[j - 1].text == ','
      2
    elsif tokens[j].space_before
      3
    end
  end

  def render(tokens, indent)
    text = String.new(' ' * indent)
    tokens.each_with_index { |t, i| text << ' ' if i > 0 && t.space_before; text << t.text }
    text.rstrip
  end

  # Word at offset positions after index i, comments are skipped
  def next_word(tokens, i, offset)
    j = i
    offset.times do
      j += 1
      j += 1 while tokens[j]&.type == :comment
    end
    tokens[j]&.type == :word ? tokens[j].text.upcase : nil
  end

  def previous_word(tokens, i)
    j = i - 1
    j -= 1 while j >= 0 && tokens[j].type == :comment
    j >= 0 && tokens[j].type == :word ? tokens[j].text.upcase : nil
  end
end
