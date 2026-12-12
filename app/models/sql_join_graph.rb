# encoding: utf-8
# Reduce the parse tree of a SQL statement (parsed by IslandSQL) to a Graphviz chart with
# - the used tables / views / inline views / CTEs as frames, grouped by query block
# - the branches of set operations (UNION, MINUS ...) as numbered frames within a common frame with the set operator
# - the attributes used in conditions as rows of these frames, together with their filter conditions
# - the join conditions as edges between the attributes of the tables
# - filters on columns of inline views and WITH clause references are also shown at the columns of the tables
#   within the inline view / WITH clause, where they act (if the column is selected there as simple column)
# - inline views are merged into the outer query block if all their used columns are unambiguously selected from their tables
#   (no GROUP BY, DISTINCT, ROWNUM etc.), the tables of the inline view are then shown directly with the join conditions
class SqlJoinGraph
  MAX_LABEL_LENGTH = 100
  COMPARISON_OPERATORS = %w[= <> != ^= < > <= >=].freeze
  PSEUDO_COLUMNS = %w[SYSDATE SYSTIMESTAMP CURRENT_DATE CURRENT_TIMESTAMP LOCALTIMESTAMP ROWNUM LEVEL USER UID NULL TRUE FALSE].freeze
  LINK_COLOR = '#2E64FE'                                                        # color of links in Panorama, see override.css
  NO_PUSH_DOWN_KEYWORDS =%w[ROWNUM OVER FETCH CONNECT MODEL ROLLUP CUBE GROUPING].freeze   # filters on the result of such query blocks do not act on their tables
  NO_MERGE_KEYWORDS = %w[GROUP HAVING DISTINCT UNIQUE COUNT SUM MIN MAX AVG LISTAGG].freeze # inline views with such query blocks are not merged
  VIEW_COMMENT_REGEX = %r{/\*\s*View\s+(\S+)\s*\*/}                               # marker of an expanded view, see SqlTextExpander

  Block     = Struct.new(:id, :ctx, :parent, :role, :nodes, :filters, :link_node, :linked)
  SetGroup  = Struct.new(:id, :parent, :items)                                  # branches of a set operation, items: [[set operator or nil for first branch, Block or SetGroup]]
  # attributes: Hash normalized name => Attribute, view_name: name of the expanded view for inline views,
  # inlined_from: Array with the descriptions of the merged inline views the table belongs to, innermost first
  Node      = Struct.new(:id, :block, :name, :alias, :kind, :attributes, :filters, :view_name, :inlined_from)
  Attribute = Struct.new(:name, :port, :filters)
  ColumnRef = Struct.new(:node, :column)
  Condition = Struct.new(:ctx, :block, :source)                                 # source: :where, :on, :outer_on

  # @param sql_text [String] the SQL text
  # @return [Hash] { dot: String with the graph in DOT notation, syntax_errors: Array of Hash with :line, :column, :message,
  #                  objects: Array of Hash with :id, :owner, :name for the tables / views that are linked in the graph by HREF="#<id>" }
  # @yield [objects] optional: called once with the tables / views of the graph (Array of Hash with :id, :owner, :name)
  # @yieldreturn [Hash] node id => Hash with :num_rows (formatted number of rows) and :last_analyzed (formatted date), shown below the table name
  # @param merge_inline_views [Boolean] merge unambiguously assignable inline views into the outer query block
  def self.build(sql_text, rankdir: 'LR', merge_inline_views: true)
    graph = new(sql_text, merge_views: merge_inline_views)
    num_rows = block_given? ? (yield(graph.objects) || {}) : {}
    graph.to_dot(rankdir, num_rows: num_rows)
  end

  def initialize(sql_text, merge_views: true)
    IslandSql.load_jars
    @parser_class = Java::ChIslandsqlGrammar::IslandSqlParser
    doc = Java::ChIslandsqlGrammar::IslandSqlDocument::Builder.new
            .sql(sql_text)
            .dialect(Java::ChIslandsqlGrammar::IslandSqlDialect::ORACLEDB)
            .build
    @syntax_errors = doc.getSyntaxErrors.map { |e| { line: e.getLine, column: e.getCharPositionInLine, message: e.getMessage } }
    @tokens     = doc.getTokenStream
    @blocks     = []
    @nodes      = []
    @conditions = []
    @usings     = []                                                            # [join clause ctx, block]
    @push_downs = []                                                            # filters for one column of a node, to show also in inline views / WITH clauses
    @node_by_from_item = {}
    @from_item_of_node = {}.compare_by_identity                                 # Node => from item ctx, by identity because Node is a mutable Struct
    @block_by_ctx = {}
    @groups     = []
    @group_of_block = {}.compare_by_identity                                    # Block => innermost SetGroup, by identity because Block is a mutable Struct
    @edges      = {}

    walk(doc.getFile, nil, nil)                                                 # pass 1: collect query blocks, tables and conditions
    build_set_groups
    @conditions.each { |c| process_condition(c) }                               # pass 2: assign conditions to joins and filters
    @usings.each { |u| process_using(*u) }
    link_remaining_blocks
    @push_downs.each { |pd| push_down_filter(*pd) }
    merge_inline_views if merge_views
    order_attributes
  end

  # @return [Array] Hash with :id, :owner (nil if not qualified), :name for all tables / views of the graph in the local DB
  def objects
    @nodes.map { |n| (ref = object_reference(n)) && { id: n.id, owner: ref[0], name: ref[1] } }.compact
  end

  # @param num_rows [Hash] node id => Hash with :num_rows (formatted number of rows) and :last_analyzed (formatted date) of the table
  def to_dot(rankdir, num_rows: {})
    @num_rows = num_rows
    dot = String.new
    dot << "digraph sql {\n"
    dot << "  graph [rankdir=#{rankdir} compound=true bgcolor=lightyellow fontname=Helvetica fontsize=10];\n"
    dot << "  node [shape=plaintext fontname=Helvetica fontsize=10];\n"
    dot << "  edge [dir=none fontname=Helvetica fontsize=9];\n"
    rendered_groups = {}.compare_by_identity
    @blocks.each do |b|
      group = top_group(b)
      if group                                                                  # all branches of the set operation are rendered together
        next if rendered_groups[group]
        rendered_groups[group] = true
        dot << group_dot(group, '  ', "<B>#{html(b.role.sub(' (set operation branch)', ''))}</B>")
      else
        dot << block_dot(b, '  ', "<B>#{html(b.role)}</B>")
      end
    end
    @edges.each_value do |e|
      attribs = []
      unless e[:labels].empty?
        attribs << "label=\"#{dot_escape(e[:labels].map { |l| truncate(l) }.join("\n"))}\""
        attribs << "tooltip=\"#{dot_escape(e[:labels].join("\n"))}\""
      end
      attribs << 'style=dashed'                 if e[:outer]
      attribs << 'taillabel="(+)"'              if e[:optional].include?(e[:from])  # optional side of the outer join
      attribs << 'headlabel="(+)"'              if e[:optional].include?(e[:to])
      attribs << 'labelfontsize=9'              unless e[:optional].empty?
      attribs << 'style=dotted dir=forward'     if e[:kind] == :link
      attribs << "ltail=cluster_#{e[:ltail]}"   if e[:ltail]
      dot << "  #{e[:from]} -> #{e[:to]} [#{attribs.join(' ')}];\n"
    end
    dot << "}\n"
    { dot: dot, syntax_errors: @syntax_errors, objects: objects }
  end

  private

  # Cluster of a query block with its tables and conditions
  def block_dot(block, indent, title)
    dot = String.new
    dot << "#{indent}subgraph cluster_#{block.id} {\n"
    dot << "#{indent}  style=\"rounded,filled\"; fillcolor=\"#fffbe0\"; color=gray;\n"
    dot << "#{indent}  label=<#{cluster_label(block, title)}>;\n"
    block.nodes.each do |n|
      if n.kind == :condition
        dot << "#{indent}  #{n.id} [shape=box style=\"rounded,filled\" fillcolor=white fontsize=9 label=\"#{dot_escape(truncate(n.name))}\" tooltip=\"#{dot_escape(n.name)}\"];\n"
      else
        dot << "#{indent}  #{n.id} [label=<#{node_label(n)}>#{node_tooltip(n)}];\n"
      end
    end
    dot << "#{indent}}\n"
  end

  # Cluster of a set operation containing the clusters of its numbered branches
  # The set operator is shown at the branches only if it matters, i.e. for mixed operators or MINUS / INTERSECT
  def group_dot(group, indent, title)
    operators = group.items.map(&:first).compact.uniq
    show_operator = operators.count > 1 || operators.any? { |o| !o.start_with?('UNION') }
    dot = String.new
    dot << "#{indent}subgraph cluster_#{group.id} {\n"
    dot << "#{indent}  style=\"rounded,filled\"; fillcolor=\"#fff3c4\"; color=gray40;\n"
    dot << "#{indent}  label=<#{title}<BR/>#{html(operators.join(' / '))}>;\n"
    group.items.each_with_index do |(operator, item), i|
      branch_title = "<B>Branch #{i + 1}#{": #{html(operator)}" if operator && show_operator}</B>"
      dot << (item.is_a?(SetGroup) ? group_dot(item, "#{indent}  ", branch_title) : block_dot(item, "#{indent}  ", branch_title))
    end
    dot << "#{indent}}\n"
  end

  # Group the query blocks that are branches of set operations
  def build_set_groups
    @blocks.each do |b|
      next if @group_of_block[b] || !b.ctx.is_a?(@parser_class::QueryBlockContext)
      root = set_operation_root(b.ctx)
      build_group(root, nil) if root
    end
  end

  # Outermost set operation the query block is a branch of
  # @return [SetSubqueryContext, nil]
  def set_operation_root(ctx)
    root = nil
    p = ctx.getParent
    while p.is_a?(@parser_class::QueryBlockSubqueryContext) || p.is_a?(@parser_class::SetSubqueryContext) || p.is_a?(@parser_class::ParenSubqueryContext)
      root = p if p.is_a?(@parser_class::SetSubqueryContext)
      p = p.getParent
    end
    root
  end

  def build_group(set_ctx, parent)
    group = SetGroup.new("s#{@groups.count + 1}", parent, [])
    @groups << group
    collect_set_operands(set_ctx, group, nil)
    group
  end

  # Add the branches of the set operation to the group, set operations in parentheses become a nested group
  def collect_set_operands(ctx, group, operator)
    case ctx
    when @parser_class::SetSubqueryContext
      (0...ctx.getChildCount).map { |i| ctx.getChild(i) }.grep(org.antlr.v4.runtime.ParserRuleContext).each do |child|
        if child.java_class.simple_name.end_with?('SetOperatorContext')
          operator = token_text(child).upcase.gsub(/\s+/, ' ')
        else
          collect_set_operands(child, group, operator)
          operator = nil
        end
      end
    when @parser_class::ParenSubqueryContext
      inner = first_rule_child(ctx)
      if inner.is_a?(@parser_class::SetSubqueryContext)
        group.items << [operator, build_group(inner, group)]
      elsif inner
        collect_set_operands(inner, group, operator)
      end
    when @parser_class::QueryBlockSubqueryContext
      block = @block_by_ctx[find_child(ctx, @parser_class::QueryBlockContext)]
      if block
        group.items << [operator, block]
        @group_of_block[block] = group
      end
    end
  end

  # Outermost set operation group of the query block, nil if the query block is not a branch of a set operation
  def top_group(block)
    group = @group_of_block[block]
    group = group.parent while group&.parent
    group
  end

  def first_block(group)
    item = group.items.first&.last
    item.is_a?(SetGroup) ? first_block(item) : item
  end

  # Query block and cluster id to link the query block with its usage: the whole set operation for branches of set operations
  # @return [Array] [Block with the anchor node, cluster id for ltail]
  def link_unit(block)
    group = top_group(block)
    group && first_block(group) ? [first_block(group), group.id] : [block, block.id]
  end

  # All query blocks of the link unit
  def unit_blocks(block)
    group = top_group(block)
    group ? @blocks.select { |b| top_group(b).equal?(group) } : [block]
  end

  # Traverse the parse tree in pre-order with an explicit stack instead of recursion,
  # because deeply nested parse trees (e.g. long expressions) would cause a StackOverflowError
  def walk(root_ctx, root_block, root_link_node)
    stack = [[root_ctx, root_block, root_link_node]]
    until stack.empty?
      ctx, block, link_node = stack.pop
      block, link_node = walk_node(ctx, block, link_node)
      (ctx.getChildCount - 1).downto(0) do |i|                                  # reverse order to process children in original order
        child = ctx.getChild(i)
        stack << [child, block, link_node] if child.is_a?(org.antlr.v4.runtime.ParserRuleContext)
      end
    end
  end

  # Process one context of the parse tree
  # @return [Array] [block, link_node] for the children of the context
  def walk_node(ctx, block, link_node)
    case ctx
    when @parser_class::QueryBlockContext
      block = new_block(ctx, block, link_node)
      link_node = nil
    when @parser_class::UpdateContext, @parser_class::DeleteContext, @parser_class::MergeContext, @parser_class::SingleTableInsertContext
      block = new_block(ctx, block, link_node)                                  # DML statements have no query block for their target table and conditions
      link_node = nil
      @conditions << Condition.new(ctx.expression, block, :on) if ctx.is_a?(@parser_class::MergeContext) && ctx.expression
    when @parser_class::TableReferenceFromItemContext, @parser_class::DmlTableExpressionClauseContext
      node = new_node(ctx, block)
      link_node = node if node.kind == :inline_view                            # the query blocks inside define this inline view
    when @parser_class::WhereClauseContext
      cond = first_rule_child(ctx)
      @conditions << Condition.new(cond, block, :where) if cond
    when @parser_class::InnerCrossJoinClauseContext, @parser_class::OuterJoinClauseContext
      source = ctx.is_a?(@parser_class::OuterJoinClauseContext) ? :outer_on : :on
      @conditions << Condition.new(ctx.cond, block, source) if ctx.cond
      @usings << [ctx, block] if ctx.K_USING
    end
    [block, link_node]
  end

  def new_block(ctx, parent, link_node)
    b = Block.new("b#{@blocks.count + 1}", ctx, parent, block_role(ctx, parent), [], [], link_node, false)
    @blocks << b
    @block_by_ctx[ctx] = b
    b
  end

  # Describe the role of the query block by its position in the parse tree
  def block_role(ctx, parent)
    case ctx
    when @parser_class::UpdateContext             then return 'UPDATE'
    when @parser_class::DeleteContext             then return 'DELETE'
    when @parser_class::MergeContext              then return 'MERGE'
    when @parser_class::SingleTableInsertContext  then return 'INSERT'
    end
    role = nil
    set_operation = ctx.getParent&.getParent.is_a?(@parser_class::SetSubqueryContext) # queryBlock -> queryBlockSubquery -> setSubquery
    p = ctx.getParent
    while p && !p.is_a?(@parser_class::QueryBlockContext)
      case p
      when @parser_class::SubqueryFactoringClauseContext then role ||= "WITH #{token_text(first_rule_child(p))}"
      when @parser_class::QueryTableExpressionContext then role ||= 'Inline view'
      when @parser_class::SelectListContext then role ||= 'Scalar subquery in SELECT list'
      when @parser_class::WhereClauseContext then role ||= 'Subquery in WHERE'
      when @parser_class::InnerCrossJoinClauseContext, @parser_class::OuterJoinClauseContext then role ||= 'Subquery in ON'
      end
      p = p.getParent
    end
    role ||= parent.nil? ? 'Main query' : 'Subquery'
    role += ' (set operation branch)' if set_operation
    role
  end

  def new_node(ctx, block, kind: nil, name: nil)
    if ctx
      if ctx.is_a?(@parser_class::DmlTableExpressionClauseContext)              # target table of DML, the alias follows as sibling
        qte       = ctx
        siblings  = (0...ctx.getParent.getChildCount).map { |i| ctx.getParent.getChild(i) }
        tab_alias = siblings[siblings.index(ctx) + 1]
        tab_alias = nil unless tab_alias.is_a?(@parser_class::SqlNameContext)
      else
        qte       = find_descendant(ctx, @parser_class::QueryTableExpressionContext)
        tab_alias = find_child(ctx, @parser_class::TableAliasContext)
      end
      kind      = qte && find_descendant(qte, @parser_class::QueryBlockContext) ? :inline_view : :table
      name      = kind == :inline_view ? 'inline view' : token_text(qte || ctx)
    end
    node = Node.new("n#{@nodes.count + 1}", block, name, tab_alias ? token_text(tab_alias) : nil, kind, {}, [], nil, [])
    node.view_name = expanded_view_name(ctx, qte) if kind == :inline_view
    @nodes << node
    block&.nodes&.<< node
    if ctx
      @node_by_from_item[ctx] = node
      @from_item_of_node[node] = ctx
    end
    node
  end

  # Split a condition into its AND-connected parts and assign them to joins or filters
  def process_condition(cond)
    return if cond.block.nil?                                                   # condition outside of any query block or DML statement
    nested_blocks = @blocks.select { |b| b.parent == cond.block && inside?(b.ctx, cond.ctx) }
    split_conjuncts(cond.ctx.getStart.getTokenIndex, cond.ctx.getStop.getTokenIndex).each do |from_idx, to_idx|
      nested = nested_blocks.select { |b| b.ctx.getStart.getTokenIndex >= from_idx && b.ctx.getStop.getTokenIndex <= to_idx }
      text   = conjunct_text(from_idx, to_idx, nested)
      refs   = column_refs(from_idx, to_idx, nested, cond.block)
      nodes  = refs.map(&:node).uniq
      suffix = cond.source == :where ? '' : ' (ON)'                            # filter in ON clause of a join

      if !nested.empty?                                                         # condition with subquery like EXISTS or IN (SELECT ...)
        targets = refs.empty? ? [anchor_node(cond.block).id] : refs.map { |r| endpoint(r) }.uniq
        nested.map { |nb| link_unit(nb) }.uniq.each do |unit_block, cluster_id|  # one link for all branches of a set operation
          targets.each { |t| add_edge(anchor_node(unit_block).id, t, :link, text, ltail: cluster_id) }
        end
        nested.each { |nb| unit_blocks(nb).each { |ub| ub.linked = true } }
      elsif nodes.count >= 2                                                    # join condition
        outer = cond.source == :outer_on || text['(+)']
        simple = simple_comparison(from_idx, to_idx, cond.block)
        if simple
          optional = outer ? [simple[0], simple[2]].select { |r| optional_side?(r, cond, text) }.map { |r| endpoint(r) } : []
          add_edge(endpoint(simple[0]), endpoint(simple[2]), :join, simple[1], outer: outer, optional: optional)
        else                                                                    # complex condition: own node connected with all attributes
          cond_node = new_node(nil, cond.block, kind: :condition, name: text)
          refs.each do |r|
            optional = outer && optional_side?(r, cond, text) ? [endpoint(r)] : []
            add_edge(endpoint(r), cond_node.id, :join, nil, outer: outer, optional: optional)
          end
        end
      elsif nodes.count == 1                                                    # filter condition for one table
        node = nodes[0]
        node_text = strip_qualifiers(text, node)
        columns = refs.map(&:column).uniq { |c| normalize(c) }
        if columns.count == 1
          attribute(node, columns[0]).filters << without_leading_column(node_text, columns[0]) + suffix
          @push_downs << [node, columns[0], node_text, [node]] unless cond.source == :outer_on
        else
          node.filters << node_text + suffix
        end
      elsif cond.block
        cond.block.filters << text + suffix
      end
    end
  end

  # Join with USING (columns): connect the column of the joined item with the first table of the left side of the join
  def process_using(join_ctx, _block)
    right = @node_by_from_item[join_ctx.fromItem]
    join_clause = join_ctx.getParent
    join_clause = join_clause.getParent until join_clause.nil? || join_clause.is_a?(@parser_class::JoinClauseContext)
    left_item = join_clause && find_descendant(join_clause, @parser_class::TableReferenceFromItemContext)
    left = left_item && @node_by_from_item[left_item]
    return unless left && right && left != right
    outer = join_ctx.is_a?(@parser_class::OuterJoinClauseContext)
    join_ctx.qualifiedName.each do |q|
      column = token_text(q)
      from   = endpoint(ColumnRef.new(left, column))
      to     = endpoint(ColumnRef.new(right, column))
      optional = []
      if outer
        optional << to   if [:left, :full].include?(outer_join_type(join_ctx))
        optional << from if [:right, :full].include?(outer_join_type(join_ctx))
      end
      add_edge(from, to, :join, 'USING', outer: outer, optional: optional)
    end
  end

  # Is the column on the optional side of an outer join, i.e. the side that is filled with NULL if no row matches?
  # Oracle syntax: column marked with (+), ANSI syntax: side of the outer join by LEFT / RIGHT / FULL
  def optional_side?(ref, cond, text)
    if text['(+)']
      qualifier = ref.node.alias || ref.node.name.split('.').last
      return text.match?(/(?<![\w$#".])#{Regexp.escape(qualifier)}\s*\.\s*#{Regexp.escape(ref.column)}\s*\(\s*\+\s*\)/i)
    end
    return false unless cond.source == :outer_on
    join_ctx = cond.ctx.getParent
    join_ctx = join_ctx.getParent until join_ctx.nil? || join_ctx.is_a?(@parser_class::OuterJoinClauseContext)
    return false if join_ctx.nil?
    from_item = @from_item_of_node[ref.node]
    joined    = !from_item.nil? && inside?(from_item, join_ctx)                 # table is part of the joined item right of LEFT / RIGHT / FULL JOIN
    case outer_join_type(join_ctx)
    when :full  then true
    when :right then !joined
    else joined
    end
  end

  # @return [Symbol] :left, :right or :full
  def outer_join_type(join_ctx)
    type = join_ctx.outerJoinType
    return :full  if type&.K_FULL
    return :right if type&.K_RIGHT
    :left
  end

  # Order the attribute rows of the tables to avoid crossing edges (barycenter heuristic):
  # Each attribute is sorted by the average relative position of the attributes it is connected to.
  # Repeated several times, so that attributes joined between two tables get the same order on both sides.
  # Graphviz considers the order of ports when arranging the nodes.
  def order_attributes
    neighbors = Hash.new { |h, k| h[k] = [] }                                   # endpoint => connected endpoints
    @edges.each_value do |e|
      neighbors[e[:from]] << e[:to]
      neighbors[e[:to]] << e[:from]
    end

    nodes_by_id = @nodes.to_h { |n| [n.id, n] }
    # Relative position 0..1 of an attribute row within its table
    port_position = lambda do |endpoint|
      node_id, port = endpoint.split(':')
      ports = nodes_by_id[node_id].attributes.values.map(&:port)
      (ports.index(port) + 0.5) / ports.count
    end
    position = lambda do |endpoint|
      if endpoint[':']
        port_position.call(endpoint)
      elsif nodes_by_id[endpoint].kind == :condition                            # condition node: average position of its attributes
        values = neighbors[endpoint].select { |e| e[':'] }.map { |e| port_position.call(e) }
        values.empty? ? 0.5 : values.sum / values.count
      else
        0.5
      end
    end

    10.times do
      @nodes.select { |n| n.attributes.count > 1 }.each do |node|
        attributes = node.attributes.values
        barycenters = attributes.each_with_index.map do |a, i|
          others = neighbors["#{node.id}:#{a.port}"].reject { |e| e.split(':').first == node.id }
          [a, others.empty? ? nil : others.sum { |e| position.call(e) } / others.count, i]
        end
        connected, unconnected = barycenters.partition { |_a, b, _i| b }        # attributes with filters only are placed at the end
        sorted = connected.sort_by { |_a, b, i| [b, i] } + unconnected
        node.attributes = sorted.to_h { |a, _b, _i| [normalize(a.name), a] }
      end
    end
  end

  # Connect inline views, CTEs and not yet connected subqueries with their usage
  def link_remaining_blocks
    cte_blocks = @blocks.select { |b| b.role.start_with?('WITH ') }
    @nodes.select { |n| n.kind == :table }.each do |n|
      cte = cte_blocks.find { |b| normalize(b.role.split(' ')[1]) == normalize(n.name) }
      next unless cte
      n.kind = :cte
      unit_block, cluster_id = link_unit(cte)
      add_edge(anchor_node(unit_block).id, n.id, :link, nil, ltail: cluster_id)
      unit_blocks(cte).each { |ub| ub.linked = true }
    end

    linked_units = {}
    @blocks.each do |b|
      next if b.linked
      if b.link_node
        set_branch = b.role[' (set operation branch)']
        b.role = "Inline view #{b.link_node.alias}".strip
        b.role << " (view #{b.link_node.view_name})" if b.link_node.view_name
        b.role << set_branch if set_branch
      end
      unit_block, cluster_id = link_unit(b)
      next if linked_units[cluster_id]                                          # one link for all branches of a set operation
      linked_units[cluster_id] = true
      if b.link_node
        add_edge(anchor_node(unit_block).id, b.link_node.id, :link, nil, ltail: cluster_id)
      elsif b.parent
        add_edge(anchor_node(unit_block).id, anchor_node(b.parent).id, :link, nil, ltail: cluster_id)
      end
    end
  end

  # Show a filter on a column of an inline view or WITH clause reference also at the column of the table in the defining query blocks
  # Recursive for nested inline views, each branch of set operations gets the filter
  # @param node [Node] the node with the filtered column
  # @param column [String] the filtered column of node
  # @param text [String] the filter condition with column as the only column
  # @param visited [Array] nodes already processed to prevent endless recursion
  def push_down_filter(node, column, text, visited)
    defining_blocks(node).each do |block|
      next unless push_down_allowed?(block)
      target = select_item_source(block, column)
      next if target.nil? || visited.include?(target.node)
      target_text = replace_column(text, column, target.column)
      filter      = without_leading_column(target_text, target.column)
      filters     = attribute(target.node, target.column).filters
      filters << filter unless filters.include?(filter)
      push_down_filter(target.node, target.column, target_text, visited + [target.node])
    end
  end

  # Query blocks that define the content of an inline view or WITH clause reference
  def defining_blocks(node)
    case node.kind
    when :inline_view then @blocks.select { |b| b.link_node == node }
    when :cte         then @blocks.select { |b| b.role.match?(/\AWITH /) && normalize(b.role.split(' ')[1]) == normalize(node.name) }
    else []
    end
  end

  # Filters on the result of the query block may only be applied to its tables if the query block has no ROWNUM, analytic functions etc.
  def push_down_allowed?(block)
    block.ctx.is_a?(@parser_class::QueryBlockContext) && !keyword_in_block?(block, NO_PUSH_DOWN_KEYWORDS)
  end

  # Does the query block contain one of the keywords outside of its nested query blocks?
  def keyword_in_block?(block, keywords)
    nested = @blocks.select { |b| b.parent.equal?(block) }
    default_token_indexes(block.ctx.getStart.getTokenIndex, block.ctx.getStop.getTokenIndex).any? do |i|
      keywords.include?(@tokens.get(i).getText.upcase) &&
        nested.none? { |b| i >= b.ctx.getStart.getTokenIndex && i <= b.ctx.getStop.getTokenIndex }
    end
  end

  # Name of the view if the inline view is the expanded text of a view, marked by a comment of SqlTextExpander
  # @return [String, nil] OWNER.NAME of the view
  def expanded_view_name(from_item, qte)
    query_block = qte && find_descendant(qte, @parser_class::QueryBlockContext)
    return nil unless query_block
    interval_text(from_item.getStart.getTokenIndex, query_block.getStart.getTokenIndex - 1)[VIEW_COMMENT_REGEX, 1]
  end

  # Merge inline views into the outer query block, innermost first by repetition
  def merge_inline_views
    loop do
      view, block, mapping = @nodes.select { |n| n.kind == :inline_view }.lazy.map { |n| merge_mapping(n) }.find(&:itself)
      break unless view
      merge_inline_view(view, block, mapping)
    end
  end

  # Check if the inline view can be merged: single query block without aggregation, ROWNUM etc.,
  # all used columns of the inline view are selected as simple columns of its tables
  # @return [Array, nil] [inline view node, defining block, Hash attribute port => ColumnRef] or nil if not mergeable
  def merge_mapping(view)
    blocks = defining_blocks(view)
    return nil unless blocks.count == 1 && view.block
    block = blocks[0]
    return nil if top_group(block) || !view.filters.empty?
    return nil if !push_down_allowed?(block) || keyword_in_block?(block, NO_MERGE_KEYWORDS)
    return nil if block.nodes.none? { |n| n.kind != :condition }
    mapping = {}
    view.attributes.each_value do |a|
      target = select_item_source(block, a.name)
      return nil if target.nil?
      mapping[a.port] = target
    end
    [view, block, mapping]
  end

  # Replace the inline view node by the tables of its query block
  def merge_inline_view(view, block, mapping)
    parent = view.block
    tables = block.nodes
    info   = view.view_name ? "view #{view.view_name}" : "inline view #{view.alias}".strip
    tables.each do |n|                                                          # also nested inline views, their tables inherit the info when merged later
      n.block = parent
      n.inlined_from.concat([info] + view.inlined_from)
    end
    position = parent.nodes.index { |n| n.equal?(view) }
    parent.nodes[position, 1] = tables                                          # tables at the place of the inline view
    parent.filters.concat(block.filters)
    @blocks.each { |b| b.parent = parent if b.parent.equal?(block) }
    @blocks.reject! { |b| b.equal?(block) }
    @nodes.reject!  { |n| n.equal?(view) }

    # Filters at the columns of the inline view are moved to the table columns, if not already there by push down
    view.attributes.each_value do |a|
      target  = mapping[a.port]
      filters = attribute(target.node, target.column).filters
      a.filters.each do |f|
        f = replace_column(f, a.name, target.column)
        plain = f.delete_suffix(' (ON)')
        if (i = filters.index(plain))
          filters[i] = f                                                        # keep the info about the ON clause
        else
          filters << f unless filters.include?(f)
        end
      end
    end

    # Edges to the inline view are connected to the table columns
    anchor = tables.find { |n| n.kind != :condition }
    map_endpoint = lambda do |ep|
      id, port = ep.split(':')
      next ep unless id == view.id
      port ? endpoint(mapping[port]) : anchor.id
    end
    old_edges = @edges.values
    @edges = {}
    old_edges.each do |e|
      next if e[:kind] == :link && e[:to] == view.id && e[:ltail] == block.id    # link from the merged query block to the inline view
      from = map_endpoint.call(e[:from])
      to   = map_endpoint.call(e[:to])
      next if from == to
      edge = add_edge(from, to, e[:kind], nil, outer: e[:outer], ltail: e[:ltail], optional: e[:optional].map(&map_endpoint))
      edge[:labels] |= e[:labels]
    end
  end

  # Find the table column that is selected as column of the query block
  # @return [ColumnRef, nil] the table column or nil if the column is not selected as simple column (expression, literal ...)
  def select_item_source(block, column)
    select_list = find_child(block.ctx, @parser_class::SelectListContext)
    return nil unless select_list
    tables = block.nodes.reject { |n| n.kind == :condition }
    (0...select_list.getChildCount).map { |i| select_list.getChild(i) }.grep(@parser_class::SelectItemContext).each do |item|
      expr      = item.getChild(0)
      expr_text = token_text(expr).gsub(/\s+/, '')
      if expr.is_a?(@parser_class::AllColumnWildcardExpressionContext)           # SELECT *
        return tables.count == 1 ? ColumnRef.new(tables[0], column) : nil
      end
      parts = expr_text.split('.')
      if parts.count == 2 && parts[1] == '*'                                    # SELECT alias.*
        table = tables.find { |n| normalize(n.alias || n.name.split('.').last) == normalize(parts[0]) }
        return ColumnRef.new(table, column) if table
        next
      end
      item_alias = item.getChildCount > 1 && item.getChild(item.getChildCount - 1).is_a?(@parser_class::SqlNameContext) ? token_text(item.getChild(item.getChildCount - 1)) : nil
      next unless normalize(item_alias || parts.last) == normalize(column)
      return nil unless parts.all? { |p| identifier?(p) } && !PSEUDO_COLUMNS.include?(parts.last.upcase)
      return tables.count == 1 ? ColumnRef.new(tables[0], parts[0]) : nil if parts.count == 1
      return nil unless parts.count == 2
      table = tables.find { |n| normalize(n.alias || n.name.split('.').last) == normalize(parts[0]) }
      return table ? ColumnRef.new(table, parts[1]) : nil
    end
    nil
  end

  # Replace the column name in the filter text by the name of the column in the inline view
  def replace_column(text, column, new_column)
    return text if normalize(column) == normalize(new_column)
    text.gsub(/(?<![\w$#".])#{column_pattern(column)}(?![\w$#"])/i) { new_column }
  end

  # Regex source matching the column name quoted or unquoted, e.g. "SQL_TEXT" and SQL_Text for "SQL_TEXT" from a view text
  def column_pattern(column)
    "\"?#{Regexp.escape(column.delete('"'))}\"?"
  end

  # Token index ranges of the AND-connected parts of a condition
  # Done on token level because AND is also used in BETWEEN and IslandSQL may nest BETWEEN wrong
  # Parentheses around a whole part are removed and the content is split again
  def split_conjuncts(start_idx, stop_idx)
    start_idx, stop_idx = strip_parentheses(start_idx, stop_idx)
    parts = []
    depth = 0
    in_between = false
    part_start = start_idx
    default_token_indexes(start_idx, stop_idx).each do |i|
      case @tokens.get(i).getText.upcase
      when '(', 'CASE'    then depth += 1
      when ')', 'END'     then depth -= 1
      when 'OR'           then return [[start_idx, stop_idx]] if depth == 0     # OR at top level: whole condition is one part
      when 'BETWEEN'      then in_between = true if depth == 0
      when 'AND'
        if depth == 0
          if in_between
            in_between = false
          else
            parts << [part_start, i - 1]
            part_start = i + 1
          end
        end
      end
    end
    parts << [part_start, stop_idx]
    return parts if parts.count == 1
    parts.flat_map { |from_idx, to_idx| split_conjuncts(from_idx, to_idx) }
  end

  # Remove parentheses enclosing the whole token range
  def strip_parentheses(start_idx, stop_idx)
    loop do
      indexes = default_token_indexes(start_idx, stop_idx)
      break if indexes.count < 2 || @tokens.get(indexes.first).getText != '(' || @tokens.get(indexes.last).getText != ')'
      depth = 0
      closing = indexes.find do |i|
        text = @tokens.get(i).getText
        depth += 1 if text == '('
        depth -= 1 if text == ')'
        depth == 0
      end
      break unless closing == indexes.last                                      # first parenthesis is closed before the end like in (a) = (b)
      start_idx = indexes[1]
      stop_idx  = indexes[-2]
    end
    [start_idx, stop_idx]
  end

  def default_token_indexes(from_idx, to_idx)
    (from_idx..to_idx).select { |i| @tokens.get(i).getChannel == org.antlr.v4.runtime.Token::DEFAULT_CHANNEL }
  end

  # Original text of the condition part with nested subqueries replaced by …
  def conjunct_text(from_idx, to_idx, nested)
    text = String.new
    pos = from_idx
    nested.sort_by { |b| b.ctx.getStart.getTokenIndex }.each do |b|
      text << interval_text(pos, b.ctx.getStart.getTokenIndex - 1) << '…'
      pos = b.ctx.getStop.getTokenIndex + 1
    end
    text << interval_text(pos, to_idx)
    text.gsub(/\s+/, ' ').strip
  end

  # Columns used in the token range, excluding nested subqueries
  # Qualified columns (alias.column) are resolved by the alias, unqualified columns only if there is exactly one table in the query block
  def column_refs(from_idx, to_idx, nested, block)
    indexes = default_token_indexes(from_idx, to_idx)
                .reject { |i| nested.any? { |b| i >= b.ctx.getStart.getTokenIndex && i <= b.ctx.getStop.getTokenIndex } }
    texts = indexes.map { |i| @tokens.get(i).getText }
    single_table = block && block.nodes.count { |n| n.kind != :condition } == 1 ? block.nodes.find { |n| n.kind != :condition } : nil
    refs = []
    texts.each_with_index do |t, i|
      next unless identifier?(t)
      prev_text = i > 0 ? texts[i - 1] : nil
      next if texts[i + 1] == '(' && texts[i + 2] != '+'                        # function call, but not outer join marker (+)
      if prev_text == '.' && i > 1                                              # column qualified by alias or table name
        node = resolve_qualifier(texts[i - 2], block)
        refs << ColumnRef.new(node, t) if node
      elsif texts[i + 1] != '.' && prev_text != ':' && single_table && unqualified_column?(indexes[i])
        refs << ColumnRef.new(single_table, t)
      end
    end
    refs.uniq { |r| [r.node.id, normalize(r.column)] }
  end

  # Check if the token is an unqualified column name in parse tree
  def unqualified_column?(token_index)
    @unqualified_column_token_indexes ||= begin
      result = {}
      collect = lambda do |ctx|
        if ctx.is_a?(@parser_class::SimpleExpressionNameContext) && !ctx.getParent.is_a?(@parser_class::QualifiedExpressionContext)
          result[ctx.getStart.getTokenIndex] = true if ctx.getStart.getTokenIndex == ctx.getStop.getTokenIndex
        end
        (0...ctx.getChildCount).each { |i| c = ctx.getChild(i); collect.call(c) if c.is_a?(org.antlr.v4.runtime.ParserRuleContext) }
      end
      @conditions.each { |c| collect.call(c.ctx) }
      result
    end
    @unqualified_column_token_indexes[token_index] && !PSEUDO_COLUMNS.include?(@tokens.get(token_index).getText.upcase)
  end

  # Comparison of exactly two qualified columns of different tables like a.x = b.y or a.x(+) = b.y
  # @return [Array, nil] [ColumnRef, operator, ColumnRef]
  def simple_comparison(from_idx, to_idx, block)
    texts = default_token_indexes(from_idx, to_idx).map { |i| @tokens.get(i).getText }
    texts = texts.join(' ').gsub('( + )', '').split
    return nil unless texts.count == 7 && texts[1] == '.' && texts[5] == '.' && COMPARISON_OPERATORS.include?(texts[3])
    left  = resolve_qualifier(texts[0], block)
    right = resolve_qualifier(texts[4], block)
    return nil unless left && right && left != right
    [ColumnRef.new(left, texts[2]), texts[3], ColumnRef.new(right, texts[6])]
  end

  # Find the node for an alias or table name in the query block or its parents
  def resolve_qualifier(qualifier, block)
    return nil unless identifier?(qualifier)
    q = normalize(qualifier)
    while block
      node = block.nodes.find { |n| n.kind != :condition && normalize(n.alias || n.name.split('.').last) == q }
      return node if node
      block = block.parent
    end
    nil
  end

  def attribute(node, column)
    node.attributes[normalize(column)] ||= Attribute.new(column, "a#{node.attributes.count + 1}", [])
  end

  # Edge endpoint at the attribute row of the table
  def endpoint(ref)
    "#{ref.node.id}:#{attribute(ref.node, ref.column).port}"
  end

  # Remove the qualifier of the own table from the condition text
  def strip_qualifiers(text, node)
    qualifier = node.alias || node.name.split('.').last
    text.gsub(/(?<![\w$#".])#{Regexp.escape(qualifier)}\s*\.\s*/i, '')
  end

  # Show the condition without the leading column if it starts with the column, e.g. "> 5" for column "x" and condition "x > 5"
  def without_leading_column(text, column)
    rest = text.sub(/\A#{column_pattern(column)}(?![\w$#])\s*/i, '')
    rest.empty? || rest == text ? text : rest
  end

  # Node to connect edges to a cluster
  def anchor_node(block)
    node = block.nodes.find { |n| n.kind != :condition }
    node || new_node(nil, block, kind: :placeholder, name: '(no table)')
  end

  # @param optional [Array] endpoints at the optional side of an outer join, marked with (+) at the end of the edge
  def add_edge(from, to, kind, label, outer: false, ltail: nil, optional: [])
    key = kind == :join ? [from, to].sort + [kind] : [from, to, kind, ltail]
    edge = @edges[key] ||= { from: from, to: to, kind: kind, labels: [], outer: false, ltail: ltail, optional: [] }
    edge[:labels] << label if label && !edge[:labels].include?(label)
    edge[:outer] ||= outer
    edge[:optional] |= optional
    edge
  end

  def cluster_label(block, title)
    label = String.new(title)
    block.filters.each { |f| label << "<BR ALIGN=\"LEFT\"/>#{html(truncate(f))}" }
    label
  end

  # Tooltip of the node, shown above the attribute rows: origin of tables of merged inline views
  def node_tooltip(node)
    return '' if node.inlined_from.empty?
    tooltip = node.inlined_from.map { |i| "Merged from #{i} into the outer query block (view inlining)" }.join("\n")
    " tooltip=\"#{dot_escape(tooltip)}\""
  end

  def node_label(node)
    bgcolor = { table: 'lightgray', inline_view: '#bfe6ff', cte: '#bfe6ff', placeholder: 'white' }[node.kind]
    title = node.kind == :cte ? "WITH #{node.name}" : node.name
    title = "view #{node.view_name}" if node.kind == :inline_view && node.view_name
    label = String.new("<TABLE BORDER=\"0\" CELLBORDER=\"1\" CELLSPACING=\"0\" CELLPADDING=\"3\">")
    ref   = object_reference(node)
    link  = ref ? " HREF=\"##{node.id}\" TITLE=\"Show description of #{html(ref.compact.join('.'))}\"" : ''   # click is handled by JS in view
    name  = "<B>#{html(truncate(title))}</B>"
    name  = "<FONT COLOR=\"#{LINK_COLOR}\">#{name}</FONT>" if ref                # linked name colored like links in Panorama
    name     = "#{name}#{"&#160;#{html(node.alias)}" if node.alias}"
    num_rows = @num_rows&.[](node.id)
    if num_rows
      # Table name and num rows in one cell as inner table without padding, to keep the line spacing small
      # TOOLTIP needs HREF to become effective, click and pointer cursor on "#" are suppressed by JS in view
      tooltip = "Number of rows of table at last analyze date #{num_rows[:last_analyzed]}"
      label << "<TR><TD BGCOLOR=\"#{bgcolor}\"><TABLE BORDER=\"0\" CELLBORDER=\"0\" CELLSPACING=\"0\" CELLPADDING=\"0\">"
      label << "<TR><TD#{link}>#{name}</TD></TR>"
      label << "<TR><TD HREF=\"#\" TOOLTIP=\"#{html(tooltip)}\"><FONT POINT-SIZE=\"8\">Num. rows: #{html(num_rows[:num_rows].to_s)}</FONT></TD></TR>"
      label << '</TABLE></TD></TR>'
    else
      label << "<TR><TD BGCOLOR=\"#{bgcolor}\"#{link}>#{name}</TD></TR>"
    end
    # Attribute and its filters in one cell, so edges can dock at the left or right side of the whole row
    node.attributes.each_value do |a|
      filters = a.filters.map { |f| "&#160;&#160;<FONT COLOR=\"#1f4e9c\">#{html(truncate(f))}</FONT>" }.join('<BR ALIGN="LEFT"/>')
      label << "<TR><TD PORT=\"#{a.port}\" BGCOLOR=\"white\" ALIGN=\"LEFT\">#{html(a.name)}#{filters}</TD></TR>"
    end
    node.filters.each { |f| label << "<TR><TD BGCOLOR=\"white\" ALIGN=\"LEFT\"><FONT COLOR=\"#1f4e9c\">#{html(truncate(f))}</FONT></TD></TR>" }
    label << '</TABLE>'
  end

  # Owner and name of a table or view in the local DB
  # @return [Array, nil] [owner or nil if not qualified, name] or nil if not a simple object name (DB link, table function ...)
  def object_reference(node)
    return nil unless node.kind == :table
    parts = node.name.split(/\s*\.\s*/)
    return nil unless parts.count.between?(1, 2) && parts.all? { |p| identifier?(p) }
    parts = parts.map { |p| normalize(p) }
    parts.count == 2 ? parts : [nil, parts[0]]
  end

  def token_text(ctx)
    interval_text(ctx.getStart.getTokenIndex, ctx.getStop.getTokenIndex).gsub(/\s+/, ' ').strip
  end

  def interval_text(from_idx, to_idx)
    return '' if to_idx < from_idx
    @tokens.getText(org.antlr.v4.runtime.misc.Interval.of(from_idx, to_idx))
  end

  def inside?(inner_ctx, outer_ctx)
    inner_ctx.getStart.getTokenIndex >= outer_ctx.getStart.getTokenIndex && inner_ctx.getStop.getTokenIndex <= outer_ctx.getStop.getTokenIndex
  end

  def first_rule_child(ctx)
    (0...ctx.getChildCount).map { |i| ctx.getChild(i) }.find { |c| c.is_a?(org.antlr.v4.runtime.ParserRuleContext) }
  end

  def find_child(ctx, clazz)
    (0...ctx.getChildCount).map { |i| ctx.getChild(i) }.find { |c| c.is_a?(clazz) }
  end

  # First descendant of the class in pre-order, without recursion to avoid StackOverflowError for deep parse trees
  def find_descendant(ctx, clazz)
    stack = [ctx]
    until stack.empty?
      current = stack.pop
      return current if !current.equal?(ctx) && current.is_a?(clazz)
      (current.getChildCount - 1).downto(0) do |i|
        child = current.getChild(i)
        stack << child if child.is_a?(org.antlr.v4.runtime.ParserRuleContext)
      end
    end
    nil
  end

  def identifier?(text)
    text.match?(/\A("[^"]+"|[A-Za-z][\w$#]*)\z/)
  end

  def normalize(name)
    name.start_with?('"') ? name.delete('"') : name.upcase
  end

  def truncate(text)
    text.length > MAX_LABEL_LENGTH ? "#{text[0, MAX_LABEL_LENGTH - 1]}…" : text
  end

  def html(text)
    ERB::Util.html_escape(unquote(text))
  end

  # Remove the quotes of identifiers that do not need them for better readability, e.g. of the result of DBMS_UTILITY.expand_sql_text
  def unquote(text)
    text&.gsub(/"([A-Z][A-Z0-9_$#]*)"/) { Regexp.last_match(1) }
  end

  def dot_escape(text)
    unquote(text).gsub('\\') { '\\\\' }.gsub('"') { '\\"' }.gsub("\n") { '\\n' }
  end
end
