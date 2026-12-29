# encoding: utf-8
require 'test_helper'
include MenuHelper
include ActionView::Helpers::TranslationHelper

class EnvControllerTest <  ActionDispatch::IntegrationTest

  setup do
    set_session_test_db_context
    initialize_min_max_snap_id_and_times
    @instance = PanoramaConnection.instance_number
  end

  # Alle Menu-Einträge testen für die der Controller eine Action definiert hat
  test "test_controllers_menu_entries_with_actions with xhr: true" do
    assert_nothing_raised do
      call_controllers_menu_entries_with_actions
    end
  end

  test "should connect to test-db with xhr: true" do
    database = get_current_database
    nonce = Encryption.new_browser_nonce                                        # Browser encrypts user and password with the same nonce
    database[:encrypted_user] = Encryption.encrypt_browser_password(database[:user], nonce: nonce)
    database[:encrypted_password] = Encryption.encrypt_browser_password(Encryption.decrypt_value(database[:password], cookies[:client_salt]), nonce: nonce)
    database[:password] = Encryption.decrypt_value(database[:password], cookies[:client_salt])

    # Test with new login parameters
    database[:save_login] = '1'                                                 # String insted of bool like for connect with saved credentials
    # accept both return formats :html and :js, depending on the use of existing TNS alias in database[:tns] or string 'host:port/service'
    post '/env/set_database_by_params', :params => { :database => database }, headers: { 'Accept' => 'text/html, application/javascript' }
    assert_response :success

    # test with stored login from previous connect (0 = first position in list of stored connections)
    post '/env/set_database_by_id', :params => {format: [:html, :js], :saved_logins_id=>'0' }
    assert_response :success

  end

  test "get_browser_nonce issues a one-time nonce usable for login" do
    post '/env/get_browser_nonce'
    assert_response :success
    nonce = response.body
    assert_match(/\A[0-9a-f]{32}\z/, nonce, 'Nonce should be 32 hex characters')
    assert_equal 'secret', Encryption.decrypt_browser_password(Encryption.encrypt_browser_password('secret', nonce: nonce))
    assert EnvController.post_only_action?(:env, :get_browser_nonce), 'GET should not be routed'
  end

  test "list_services with xhr: true" do
    post '/env/list_services', :params => {:format=>:html }
    assert_response :success

    post '/env/list_services', :params => {:format=>:html, instance: @instance }
    assert_response :success

    if get_db_version >= '12.1'
      post '/env/list_services', :params => {:format=>:html, pdb_name: 'ORCLPDB1' }
      assert_response :success

      post '/env/list_services', :params => {:format=>:html, instance: @instance, pdb_name: 'ORCLPDB1' }
      assert_response :success
    end

    post '/env/list_service_stats_current', :params => {:format=>:html, service_name: 'ORCLPDB1' }
    assert_response :success

    post '/env/show_service_stats_historic', :params => {:format=>:html, service_name: 'ORCLPDB1' }
    assert_response :success

    post '/env/show_service_stats_historic', :params => {:format=>:html, service_name: 'ORCLPDB1'}
    assert_response :success

    post '/env/list_service_stats_historic', :params => {:format=>:html, service_name: 'ORCLPDB1', instance: @instance, time_selection_start: @time_selection_start, time_selection_end: @time_selection_end }
    assert_response_success_or_management_pack_violation('list_service_stats_historic')

    post '/env/list_service_stats_historic', :params => {:format=>:html, service_name: 'ORCLPDB1', instance: nil, time_selection_start: @time_selection_start, time_selection_end: @time_selection_end }
    assert_response_success_or_management_pack_violation('list_service_stats_historic')
  end

  test "list_diag_info with xhr: true" do
    post '/env/list_diag_info', :params => {:format=>:html, instance: @instance }
    assert_response :success
  end

=begin
  test "should throw oracle-error from test-db" do
  # Test führt aktuell zu account locked
    set_dummy_db_connection
    real_passwd = session[:database][:password]
    params = session[:database]
    params[:password] = "hugo"
    post :set_database_by_params, :format=>:html, :database => params
    assert_response :success
    expected_fehler_text = "Fehler bei Anmeldung an DB"
    assert @response.body.include?(expected_fehler_text),
      "erwarteter Fehlertext '#{expected_fehler_text}' nicht in Response '#{@response.body}'"

    # Rücksetzen Connection, damit nächster Zugriff reconnect ausführt
    session[:database][:password] = real_passwd
    open_oracle_connection
  end
=end


  def exec_menu_entry_action(menu_entry)
    menu_entry[:content].each do |m|
      exec_menu_entry_action(m) if m[:class] == "menu"       # Rekursives Abtauchen in Menüstruktur
      if m[:class] == "item" && !controller_action_defined?(m[:controller], m[:action])
        Rails.logger.info "calling #{m[:controller]}/#{m[:action]}"
        get '/env/render_menu_action', :params => {:format=>:html, :redirect_controller => m[:controller], :redirect_action => m[:action], :update_area=>:hugo}
        assert_response :success, "Error executing #{m[:controller]}/#{m[:action]}, response_code=#{@response.response_code}"
      end
    end
  end

  # Test aller generischer Menü-Einträge ohne korrespondierende Action im konkreten Controller
  test "render_menu_action with xhr: true" do
    assert_nothing_raised do
      menu_content.each do |mo|
        exec_menu_entry_action(mo)
      end
    end
  end

  # render_menu_action must not render partials which are not menu entries without own action
  test "render_menu_action rejects other partials" do
    [
      %w[admin connection_pool],                                                # admin partial without admin authentication
      %w[admin show_usage_history],
      %w[panorama_sampler list_config],
      %w[dba show_dashboard],                                                   # menu entry with own action, checks of action must not be bypassed
      %w[dba ../../layouts/default],                                            # no menu entry at all
      ['', ''],
    ].each do |controller, action|
      post '/env/render_menu_action', params: { format: :html, redirect_controller: controller, redirect_action: action, update_area: :hugo }
      assert_response :error, "render_menu_action should reject #{controller}/#{action}"
      assert_no_match(/Connection URL/, @response.body, "No content of #{controller}/#{action} expected")
    end
  end

  # Stored XSS: last_used_menu_controller/action of any request are used to build JS in repeat_last_menu_action
  test "repeat_last_menu_action accepts only plain identifiers" do
    post '/env/list_options', params: { format: :html, update_area: :hugo, last_used_menu_controller: 'env', last_used_menu_action: 'list_options' }
    assert_response :success
    get '/env/repeat_last_menu_action', params: { format: :js }, xhr: true
    assert_response :success
    assert_equal 'jQuery("#menu_env_list_options").click();', @response.body

    post '/env/list_options', params: { format: :html, update_area: :hugo, last_used_menu_controller: "x').click();alert(1);//", last_used_menu_action: 'a' }
    assert_response :success
    get '/env/repeat_last_menu_action', params: { format: :js }, xhr: true
    assert_response :success
    assert_no_match(/alert/, @response.body, 'Invalid identifier must not be stored and rendered')
    assert_equal 'jQuery("#menu_env_list_options").click();', @response.body, 'Previous valid value remains'
  end

  test "get_tnsnames_content with xhr: true" do
    get '/env/get_tnsnames_content',  :params => {:format=>:js, :target_object=>:database}
    assert_response :success
  end

  test "choose_managent_pack_license with xhr: true" do
    # :panorama_sampler excluded because it is tested with panorama_sampler_schema by set_management_pack_license
    [:diagnostics_pack, :diagnostics_and_tuning_pack, :none].each do |license|
      post '/env/choose_managent_pack_license',  :params => {:format=>:html, :management_pack_license => license }
      assert_response :success
    end
  end

  test 'set_management_pack_license with xhr: true' do
    [:diagnostics_pack, :diagnostics_and_tuning_pack, :panorama_sampler, :none].each do |license|
      post '/env/set_management_pack_license', :params => {:format=>:html, :management_pack_license => license }
      assert_response :success
    end
  end

  test "dbids with xhr: true" do
    post '/env/list_dbids', :params => {:format=>:html, :update_area=>:hugo}
    assert_response :success

    post '/env/set_dbid', :params => {:format=>:html, :dbid =>get_dbid, :update_area=>:hugo }  # Alten Wert erneut setzen um andere Tests nicht zu gefährden
    assert_response :success
  end

  test "Startup_Without_Ajax" do
    # Index destroys your cuurent session, therefore ist should be the last action of test
    get '/env/index', :params => {:format=>:js}
    assert_response :success

    post '/env/set_locale', :params => {:format=>:js, :locale=>'de'}
    assert_response :success

    post '/env/set_locale', :params => {:format=>:js, :locale=>'en'}
    assert_response :success
  end

end
