require 'test_helper'

# Guard for EnvController::POST_ONLY_ACTIONS
# Rails does not verify the CSRF token for GET requests. Every public controller action that changes state
# must therefore be routed as POST only. This test scans the source of all routed actions for state changing
# calls and fails if such an action is still reachable by GET.
class PostOnlyActionsTest < ActiveSupport::TestCase

  # Source code patterns that indicate a state change
  STATE_CHANGING_PATTERNS = {
    'SQL execution'           => /\b(sql_execute|exec_query)\b/,
    'ClientInfoStore write'   => /ClientInfoStore\.(write|update|delete)\w*/,
    # Helpers writing to ClientInfoStore. Not save_session_time_selection / set_cached_time_selection_*: they only cache the time selection of read-only lists
    'Session setting write'   => /\b(set_cached_(?!time_selection_)\w+|set_current_database|persist_\w+)\b/,
    'Cookie write'            => /cookies(\.\w+)*\[[^\]]+\]\s*=(?!=)|cookies\.delete/,
    'Sampler config change'   => /PanoramaSamplerConfig\.(add|delete|modify|import|save|store|clear)\w*/,
    'Log level change'        => /Rails\.logger\.level\s*=(?!=)/,
    'File write'              => /File\.(write|delete)|FileUtils\./,
  }.freeze

  # Actions that change state but must stay reachable by GET, with reason
  GET_ALLOWED = {
    'env/index'                         => 'Entry point of the application (root URL, bookmarks), initializes client key and browser tab',
    'application/begin_request'         => 'before_action, public but no template, results in error if called as action',
    'env/start_page'                    => 'Stores only the CDB flag read from the connected DB in the current database settings',
  }.freeze

  test "state changing actions are routed as POST only" do
    violations = []
    EnvController.routing_actions(Rails.root.join('app', 'controllers').to_s).each do |r|
      key = "#{r[:controller]}/#{r[:action]}"
      next if EnvController.post_only_action?(r[:controller], r[:action])
      next if GET_ALLOWED.key?(key)

      klass = "#{r[:controller].camelize}Controller".constantize
      next unless klass.action_methods.include?(r[:action])                     # protected methods are routed but not dispatchable

      body = method_body(klass, r[:action])
      STATE_CHANGING_PATTERNS.each do |name, pattern|
        violations << "#{key} (#{name})" if body.match?(pattern)
      end
    end

    assert violations.empty?, "State changing actions reachable by GET, add them to EnvController::POST_ONLY_ACTIONS " \
                              "or to GET_ALLOWED of this test with reason:\n#{violations.join("\n")}"
  end

  test "POST_ONLY_ACTIONS contains only existing public actions" do
    EnvController::POST_ONLY_ACTIONS.each do |controller, actions|
      klass = "#{controller.camelize}Controller".constantize
      actions.each do |action|
        assert klass.action_methods.include?(action),
               "EnvController::POST_ONLY_ACTIONS: #{controller}/#{action} is not a public action"
      end
    end
  end

  private

  # Source lines of the method from 'def' up to the first 'end' indented not deeper than 'def'
  # (tolerates wrong indentation of 'def' by one blank) or up to the next method definition
  def method_body(klass, action)
    file, line = klass.instance_method(action).source_location
    lines = File.readlines(file)[(line - 1)..]
    indent = lines.first[/\A */].length
    body = [lines.first]
    lines.drop(1).each do |l|
      break if l.match?(/\A {0,#{indent}}(def|private|protected|public)\b/)   # next method or visibility section
      body << l
      break if l.match?(/\A {0,#{indent}}end\b/)
    end
    body.join
  end
end
