# encoding: utf-8
require 'test_helper'

# Execution of WorkerThreadTest is precondition for successful run (initial table creation must be executed before this test)

class ApplicationControllerTest < ActionDispatch::IntegrationTest
  include MenuHelper

  # Test for XSS vulnerability in parameters
  test "check_params_4_vulnerability with xhr: true" do
    [
      "<SCRiPT>alert('Evil');</script>",
      "<SCRIPT>alert('Evil');</script>",
      "<scrIpt>alert('Evil');</script>",
      "&lt;scrIpt&gt;alert('Evil');&lt;/script&gt;",
      "&#x3C;&#x73;&#x63;&#x72;&#x69;&#x70;&#x74;&#x3E;",                       # <script> as HTML unicode entities
      "&lt; &#x73;c&#x72;I&#x70;&#x74;&#x3E;",                                  # mixedTML unicode entities
      "onload\n = 'alert(1)'",                                                  # Event handler
      { wrapped: "<SCRiPT>alert('Evil');</script>" }
    ].each do |param|
      post '/env/set_database_by_params', params: { format: :html, evil: param }
      assert_response :error
    end
  end

  # Reflected XSS: parameters must not break out of the JS string in exec_in_blank_tab / create_blank_tab
  test "exec_in_blank_tab and create_blank_tab escape parameters" do
    set_session_test_db_context
    evil = "';alert(1);'"                                                       # passes check_params_4_vulnerability
    target = { blank_controller: 'dba_sga', blank_action: 'report_sql', sql_id: evil }

    get '/application/exec_in_blank_tab', params: target.merge(format: :html)
    assert_response :success
    assert_no_match(/';alert\(1\)/, @response.body)
    assert_match(/window\.location\.href="\/dba_sga\/report_sql\?/, @response.body)
    assert @response.body.include?(CGI.escape(evil)), 'Parameter should be URL-encoded'

    post '/application/create_blank_tab', params: target.merge(format: :js), xhr: true
    assert_response :success
    assert_no_match(/';alert\(1\)/, @response.body)
    assert_match(/window\.open\("\/application\/exec_in_blank_tab\?/, @response.body)
  end

  test "exec_in_blank_tab and create_blank_tab accept only whitelisted targets" do
    set_session_test_db_context
    [
      { blank_controller: 'dba',         blank_action: 'list_sessions' },        # controller not in whitelist
      { blank_controller: 'dba_history', blank_action: 'report_sql' },           # action not allowed for controller
      { blank_controller: 'dba_sga' },                                           # action missing
      { blank_action:     'report_sql' },                                        # controller missing
    ].each do |target|
      get '/application/exec_in_blank_tab', params: target.merge(format: :html)
      assert_response :error, "exec_in_blank_tab should reject #{target}"

      post '/application/create_blank_tab', params: target.merge(format: :js), xhr: true
      assert_response :error, "create_blank_tab should reject #{target}"
    end
  end

  # Fetch Metadata check in ApplicationController#reject_cross_site_request
  test "cross-site requests are rejected except for entry points" do
    %w[cross-site same-site].each do |fetch_site|
      headers = { 'Sec-Fetch-Site' => fetch_site }
      get  '/env/list_diag_info',      headers: headers
      assert_response :forbidden, "GET with Sec-Fetch-Site=#{fetch_site}"
      post '/env/get_browser_nonce',   headers: headers
      assert_response :forbidden, "POST with Sec-Fetch-Site=#{fetch_site}"
      get  '/application/exec_in_blank_tab', params: { blank_controller: 'dba_sga', blank_action: 'report_sql' }, headers: headers
      assert_response :forbidden, "exec_in_blank_tab with Sec-Fetch-Site=#{fetch_site}"

      get '/', headers: headers                                                 # entry point by link from other site remains possible
      assert_response :success, "Root with Sec-Fetch-Site=#{fetch_site}"
      get '/env/index', headers: headers
      assert_response :success, "env/index with Sec-Fetch-Site=#{fetch_site}"
    end
  end

  test "same-origin, user initiated and requests without Fetch Metadata are not affected" do
    [{ 'Sec-Fetch-Site' => 'same-origin' }, { 'Sec-Fetch-Site' => 'none' }, {}].each do |headers|
      post '/env/get_browser_nonce', headers: headers
      assert_response :success, "POST with headers #{headers}"
    end
  end
end
