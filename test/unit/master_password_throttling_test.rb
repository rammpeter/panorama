require 'test_helper'

# Throttling of master password attempts in AdminController, tested without DB connection
class MasterPasswordThrottlingTest < ActiveSupport::TestCase

  setup do
    @saved_trusted_proxy_ranges = Panorama::Application.config.panorama_trusted_proxy_ranges
    reset_throttling
  end

  teardown do
    Panorama::Application.config.panorama_trusted_proxy_ranges = @saved_trusted_proxy_ranges
    reset_throttling
  end

  def reset_throttling
    AdminController.class_variable_set(:@@master_password_failures, {})
    AdminController.class_variable_set(:@@master_password_global_failures, [])
    AdminController.class_variable_set(:@@master_password_global_blocked_until, Time.at(0))
  end

  def trusted_proxies(*ranges)
    Panorama::Application.config.panorama_trusted_proxy_ranges = ranges.map { |r| IPAddr.new(r) }
  end

  # Controller with a request from remote_addr with optional X-Forwarded-For header
  def controller_for(remote_addr, forwarded_for = nil)
    env = { 'REMOTE_ADDR' => remote_addr }
    env['HTTP_X_FORWARDED_FOR'] = forwarded_for if forwarded_for
    controller = AdminController.new
    controller.request = ActionDispatch::TestRequest.create(env)
    controller
  end

  def client_address(remote_addr, forwarded_for = nil)
    controller_for(remote_addr, forwarded_for).send(:master_password_client_address)
  end

  def fail_attempt(remote_addr, forwarded_for = nil)
    controller_for(remote_addr, forwarded_for).send(:register_master_password_failure)
  end

  def blocked_seconds(remote_addr, forwarded_for = nil)
    controller_for(remote_addr, forwarded_for).send(:master_password_blocked_seconds)
  end

  test "X-Forwarded-For is ignored without trusted proxies" do
    trusted_proxies
    assert_equal '10.1.2.3', client_address('10.1.2.3', '1.2.3.4')
    assert_equal '8.8.8.8',  client_address('8.8.8.8',  '1.2.3.4')
    assert_equal '10.1.2.3', client_address('10.1.2.3')
  end

  test "X-Forwarded-For is evaluated only for requests from trusted proxies" do
    trusted_proxies('10.0.0.1', '192.168.10.0/24')
    assert_equal '10.20.30.40', client_address('10.0.0.1', '10.20.30.40'),                'Client behind trusted proxy'
    assert_equal '10.20.30.40', client_address('10.0.0.1', '6.6.6.6, 10.20.30.40'),       'Address prepended by client is not used'
    assert_equal '10.20.30.40', client_address('10.0.0.1', '6.6.6.6, 10.20.30.40, 192.168.10.5'), 'Chain of trusted proxies'
    assert_equal '10.9.9.9',    client_address('10.9.9.9', '1.2.3.4'),                    'Request not from trusted proxy'
    assert_equal '10.0.0.1',    client_address('10.0.0.1'),                               'Proxy without X-Forwarded-For'
    assert_equal 'invalid',     client_address('10.0.0.1', 'invalid'),                    'Invalid entry is no trusted proxy'
  end

  test "changing X-Forwarded-For does not bypass the client throttling" do
    trusted_proxies
    (AdminController::MASTER_PASSWORD_FREE_ATTEMPTS + 1).times do |i|
      fail_attempt('10.1.2.3', "1.2.3.#{i}")
    end
    assert blocked_seconds('10.1.2.3', '1.2.3.200') > 0, 'Client should be blocked regardless of X-Forwarded-For'
    assert_equal 0, blocked_seconds('10.1.2.4'),         'Other clients are not blocked yet'
  end

  test "failed attempts from many clients block all clients" do
    trusted_proxies
    AdminController::MASTER_PASSWORD_GLOBAL_FREE_ATTEMPTS.times do |i|
      fail_attempt("10.1.#{i / 250}.#{i % 250}")                                # each client stays below its own limit
    end
    assert_equal 0, blocked_seconds('10.200.0.1'), 'No global block within the free attempts'

    fail_attempt('10.200.0.2')
    assert blocked_seconds('10.200.0.1') > 0, 'Global block after exceeding the free attempts of all clients'
  end

  test "delay grows exponentially up to the maximum" do
    controller = AdminController.new
    assert_equal 0,  controller.send(:master_password_delay, 3, 3)
    assert_equal 2,  controller.send(:master_password_delay, 4, 3)
    assert_equal 4,  controller.send(:master_password_delay, 5, 3)
    assert_equal AdminController::MASTER_PASSWORD_MAX_BLOCK_SECONDS, controller.send(:master_password_delay, 100, 3)
  end
end
