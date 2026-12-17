# encoding: utf-8
require 'test_helper'

class AdminControllerTest < ActionDispatch::IntegrationTest
  include AdminHelper

  setup do
    set_session_test_db_context
    Panorama::Application.config.panorama_master_password = 'hugo'
  end

  def admin_login
    # Set a valid JWT with cookie
    post '/admin/admin_logon',  :params => {:format=>:html,
                                            origin_controller: :admin,
                                            origin_action: :master_login,
                                            encrypted_master_password: Encryption.encrypt_browser_password(Panorama::Application.config.panorama_master_password)
    }
    assert_response :redirect, log_on_failure('Should be redirecte to a dummy page after successful logon')
  end

  def admin_logout
    post '/admin/admin_logout',  :params => {:format=>:html}
    assert_response :success, log_on_failure('Logout from admin should succeed')
  end

  def usage_file_exists?
    File.open(Panorama::Application.config.usage_info_filename, "r")
    Rails.logger.info "UsageControllerTest.usage_file_exists?: Test executed because usage #{Panorama::Application.config.usage_info_filename} file exists. PWD = #{Dir.pwd}"
    true
  rescue Exception
    Rails.logger.info "UsageControllerTest.usage_file_exists?: Test skipped because usage #{Panorama::Application.config.usage_info_filename} file does not exist. PWD = #{Dir.pwd}"
    false
  end

  # Called from menu entry "Spec. additions"/"Admin login"
  test "master_login with xhr: true" do
    admin_logout
    get '/admin/master_login',  :params => {:format=>:html}
    assert_response :redirect, log_on_failure('Should be redirecte to login page')

    admin_login
    get '/admin/master_login',  :params => {:format=>:html}
    assert_response :success, log_on_failure('Should refresh menu with admin menu with valid JWT in cookie')
  end

  test "show_admin_logon with xhr: true" do
    get '/admin/show_admin_logon',  :params => {:format=>:html, origin_controller: :admin, origin_action: :master_login}
    assert_response :success, log_on_failure('Should show the logon dialog')
  end

  test "admin_logon with xhr: true" do
    # Set a valid JWT with cookie
    post '/admin/admin_logon',  :params => {:format=>:html,
                                            origin_controller: :admin,
                                            origin_action: :master_login,
                                            encrypted_master_password: Encryption.encrypt_browser_password(Panorama::Application.config.panorama_master_password)
    }
    assert_response :redirect, log_on_failure('Should be redirecte to a dummy page after successful logon')

    # Set a valid JWT with cookie
    post '/admin/admin_logon',  :params => {:format=>:html,
                                            origin_controller: :admin,
                                            origin_action: :master_login,
                                            encrypted_master_password: Encryption.encrypt_browser_password('false')
    }
    assert response.body['show_popup_message'], log_on_failure('Should raise popup dialog due to wrong password')
  end

  test "admin_logout with xhr: true" do
    post '/admin/admin_logout',  :params => {:format=>:html}
    assert_response :success, log_on_failure('Logout from admin')
  end

  test "admin JWT cookie is secure for HTTPS requests only" do
    [true, false].each do |use_https|
      https!(use_https)
      admin_login
      master_line = Array(response.headers['Set-Cookie']).flat_map { |h| h.split("\n") }.find { |l| l.start_with?('master=') }
      assert master_line, 'Cookie master should be set'
      assert_equal use_https, master_line.downcase.include?('; secure'), "HTTPS=#{use_https}: #{master_line}"
      assert master_line.downcase.include?('; httponly'), "Cookie master should be httponly: #{master_line}"
    end
  end

  test "replayed encrypted master password is not accepted" do
    encrypted_master_password = Encryption.encrypt_browser_password(Panorama::Application.config.panorama_master_password)
    params = {format: :html, origin_controller: :admin, origin_action: :master_login, encrypted_master_password: encrypted_master_password}
    post '/admin/admin_logon', params: params
    assert_response :redirect, log_on_failure('First use of encrypted password should succeed')

    admin_logout
    post '/admin/admin_logon', params: params
    assert_response 500, log_on_failure('Replay of encrypted password should be rejected')
    get '/admin/show_log_level',  :params => {:format=>:html}
    assert_response :redirect, log_on_failure('No admin access after replay')
  end

  test "admin JWT is revoked by admin_logout" do
    admin_login
    stolen_token = cookies[:master]
    assert stolen_token.present?, log_on_failure('JWT cookie should be set after logon')
    get '/admin/show_log_level',  :params => {:format=>:html}
    assert_response :success, log_on_failure('Token should be valid before logout')

    admin_logout
    cookies[:master] = stolen_token                                             # Reuse a copy of the token after logout
    get '/admin/show_log_level',  :params => {:format=>:html}
    assert_response :redirect, log_on_failure('Revoked token should not be accepted anymore')
  end

  test "admin JWT without jti is not accepted" do
    admin_login
    cookies[:master] = JWT.encode({exp: 1.hour.from_now.to_i}, Encryption.jwt_key(cookies[:client_salt]), 'HS256')
    get '/admin/show_log_level',  :params => {:format=>:html}
    assert_response :redirect, log_on_failure('Token without jti should not be accepted')
  end

  test "admin JWT signed with old concatenated secret is not accepted" do
    admin_login
    payload = JWT.decode(cookies[:master], nil, false)[0]                       # Valid payload with jti, only the signing key differs
    cookies[:master] = JWT.encode(payload, "#{cookies[:client_salt]}#{Panorama::Application.config.secret_key_base}", 'HS256')
    get '/admin/show_log_level',  :params => {:format=>:html}
    assert_response :redirect, log_on_failure('Token signed with old secret should not be accepted')
  end

  test "set_log_level with xhr: true" do
    admin_logout
    post '/admin/set_log_level',  :params => {:format=>:html, log_level: :DEBUG}
    assert_response :redirect, log_on_failure("Should be redirected to logon request but is #{@response.response_code}" )

    admin_login
    post '/admin/set_log_level',  :params => {:format=>:html, log_level: :INFO}
    assert_response :success, log_on_failure('Should set log level')
    assert @@log_level_aliases[Rails.logger.level] == 'INFO', log_on_failure('Log level should be INFO now')
    post '/admin/set_log_level',  :params => {:format=>:html, log_level: :DEBUG}
    assert_response :success, log_on_failure('Should set log level')
    assert @@log_level_aliases[Rails.logger.level] == 'DEBUG', log_on_failure('Log level should be DEBUG now')
  end

  test "show_usage_history with xhr: true" do
    if usage_file_exists?
      admin_logout
      get '/admin/show_usage_history', :params => {:format=>:html }
      assert_response :redirect, log_on_failure('Should be redirected to logon request')

      admin_login
      get '/admin/show_usage_history', :params => {:format=>:html }
      assert_response :success, log_on_failure('Should succeed')
    end
  end

  test "usage_detail_sum with xhr: true" do
    if usage_file_exists?
      admin_logout
      post '/admin/usage_detail_sum', :params => {format: :html }
      assert_response :redirect, log_on_failure('Should be redirected to logon request')

      admin_login
      ['Database', 'IP_Address', 'Controller', 'Action'].each do |groupkey|
        [{'Month' => '2017/05'}, {'Database' => 'Hugo'}, {'IP_Address' => '0.0.0.0'}, {'Controller' => 'Hugo'}, {'Action' => 'Hugo'}].each do |filter|
          post '/admin/usage_detail_sum', :params => {format: :html, groupkey: groupkey, filter: filter }
          assert_response :success, log_on_failure('Should succeed')
        end
      end
    end
  end

  test "single_record with xhr: true" do
    if usage_file_exists?
      admin_logout
      post '/admin/usage_single_record', :params => {format: :html }
      assert_response :redirect, log_on_failure('Should be redirected to logon request')

      admin_login
      [{'Month' => '2017/05'}, {'Database' => 'Hugo'}, {'IP_Address' => '0.0.0.0'}, {'Controller' => 'Hugo'}, {'Action' => 'Hugo'}].each do |filter|
        post '/admin/usage_single_record', :params => {format: :html, filter: filter }
        assert_response :success, log_on_failure('Should succeed')
      end
    end
  end

  test "connection_pool with xhr: true" do
    admin_logout
    get '/admin/connection_pool', :params => {:format=>:html }
    assert_response :redirect, log_on_failure('Should be redirected to logon request')
    admin_login
    get '/admin/connection_pool', :params => {:format=>:html }
    assert_response :success, log_on_failure('Should succeed')
  end


end
