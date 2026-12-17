require 'test_helper'

# Cookies must be marked as secure if the request came by HTTPS, but remain usable over plain HTTP
class SecureCookieTest < ActionDispatch::IntegrationTest

  # @return [Hash] cookie name => Set-Cookie line of the last response
  def set_cookie_lines
    Array(response.headers['Set-Cookie']).flat_map { |h| h.split("\n") }.map { |line| [line.split('=', 2)[0], line] }.to_h
  end

  def assert_cookies(expect_secure)
    lines = set_cookie_lines
    %w[client_key client_salt].each do |name|
      assert lines.key?(name), "Cookie #{name} should be set, but only #{lines.keys} found"
      assert_equal expect_secure, lines[name].downcase.include?('; secure'), "Cookie #{name}: #{lines[name]}"
      assert lines[name].downcase.include?('; httponly'), "Cookie #{name} should be httponly: #{lines[name]}"
    end
    # The session cookie is not written in test because CSRF protection is disabled, so check the request specific session options
    assert_equal expect_secure, !!request.session_options[:secure], 'Session cookie secure option'
  end

  test "cookies are secure for HTTPS requests" do
    https!
    get '/env/index'
    assert_response :success
    assert_cookies(true)
  end

  test "cookies are not secure for HTTP requests" do
    https!(false)
    get '/env/index'
    assert_response :success
    assert_cookies(false)
  end
end
