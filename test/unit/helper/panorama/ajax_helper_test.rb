require 'test_helper'

class AjaxHelperTest < ActionView::TestCase
  include AjaxHelper

  EVIL = "${alert(1)}`</script><img src=x onerror=alert(2)>\\\"'&quot;"

  setup do
    request.path_parameters.merge!(controller: 'dba', action: 'list_x')
    request.parameters[:sql_id] = EVIL
  end

  # Decode the HTML entities like the browser does for attribute values
  def decode_attr(value)
    CGI.unescapeHTML(value)
  end

  test "recall params are passed to copy_to_clipboard as JSON string literal" do
    action = get_recall_params_info_for_render_page_caption[:action]
    literal = action[/\Acopy_to_clipboard\((".*?[^\\]")\);/, 1]
    assert literal, "copy_to_clipboard with string literal expected in #{action}"
    assert_equal request.parameters.except(:update_area, :browser_tab_id).to_json, JSON.parse(literal), 'JS gets back the exact JSON'
    assert action.start_with?('copy_to_clipboard("'), 'String literal in double quotes, not template literal'
  end

  test "render_command_array_menu passes items as JSON string literal" do
    html = render_command_array_menu([get_recall_params_info_for_render_page_caption,
                                      { name: :n2, caption: "Cap 'q'", hint: "Hint\nline", icon_class: 'c', action: "do_it('a');" }])
    onclick = decode_attr(html[/onclick="([^"]*)"/, 1])
    literal = onclick[/render_command_array_menu\('[^']+', event, (".*")\);/m, 1]
    assert literal, "render_command_array_menu with string literal expected in #{onclick}"
    items = JSON.parse(literal)                                                 # valid JS/JSON string literal
    assert items.include?('copy_to_clipboard('), 'Items contain the recall action'
    assert items.include?("do_it('a');"),        'Items contain the action unchanged'
    assert_no_match(/<\/script|<img/i, html)
  end
end
