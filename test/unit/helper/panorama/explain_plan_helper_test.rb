require 'test_helper'

class ExplainPlanHelperTest < ActionView::TestCase
  include ExplainPlanHelper

  # Avoid access to ClientInfoStore
  def explain_plan_col_setting
    {}
  end

  test "toggle_column does not allow request parameters to break out of JS" do
    params[:update_area] = "area');alert(1);//"
    params[:sql_id]      = "${alert(2)}`</script><img src=x onerror=alert(3)>"
    params[:owner]       = "\\'\"&quot;"

    js = toggle_column(header: 'Object alias')[:action]

    # Request content must be passed only as JSON literals, which give back exactly the original values
    match = js.match(/ajax_html\((".*?"), '[a-z_]*', '[a-z_]*',\s*(\{.*?\})\s*\);/m)
    assert match, "ajax_html call not found in #{js}"
    assert_equal params[:update_area],         JSON.parse(match[1])
    assert_equal params.permit!.to_h,          JSON.parse(match[2])

    assert_no_match(/<\/script/i,     js, 'No end of script block')
    assert_no_match(/<img/i,          js)
    assert_no_match(/&quot;/,         js, '& must be escaped, entities would be decoded before execution in command menu')
  end
end
