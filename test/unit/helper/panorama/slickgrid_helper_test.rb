require 'test_helper'

class SlickgridHelperTest < ActionView::TestCase
  include SlickgridHelper

  PAYLOAD = "</script><img src=x onerror=alert(1)><!--"

  test "escape_js_chars prevents breaking out of script block" do
    [:escape_js_chars, :ecape_js_chars_without_br].each do |method|
      result = send(method, PAYLOAD)
      assert_no_match(/</, result, "#{method} must not leave '<' in JS string")
      assert_no_match(/>/, result, "#{method} must not leave '>' in JS string")
      assert result.include?('\u003c/script\u003e'), "#{method}: unexpected result #{result}"
    end
  end

  test "escape_js_chars keeps existing escaping" do
    assert_equal "a&#39;b&#92;c<br>d", escape_js_chars("a'b\\c\nd\r")
    assert_equal 'a\nb', ecape_js_chars_without_br("a\nb")
    assert_nil escape_js_chars(nil)
  end

  test "linked cell content with HTML payload is not unescaped into script block" do
    # Cell with link: strip_inner_html converts &lt; back to < via Nokogiri
    celldata = "<a href=\"#\">#{my_html_escape(PAYLOAD)}</a>"
    stripped = strip_inner_html(celldata)
    assert stripped.include?('</script>'), 'Precondition: strip_inner_html decodes entities'

    js = "'#{escape_js_chars(stripped)}' '#{escape_js_chars(celldata)}'"
    assert_no_match(/<\/script/i, js)
    assert_no_match(/<img/i, js)
    assert_no_match(/<!--/, js)
  end
end
