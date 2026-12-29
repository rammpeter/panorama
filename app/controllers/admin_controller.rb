# encoding: utf-8

require 'ipaddr'
require 'logger'

class AdminController < ApplicationController
  include AdminHelper
  include MenuHelper

  # Called from menu entry "Spec. additions"/"Admin login"
  def master_login
    return if force_login_if_admin_jwt_not_valid                                # Ensure valid authentication and suppress double rendering in tests
    render html: "<script type='text/javascript'>
      #{build_main_menu_js_code}
      show_status_bar_message('New submenu \"Admin\" added for administrative functions.');
      </script>".html_safe
  end

  # Called from restricted pages if not authorized before
  def show_admin_logon
    @origin_controller = prepare_param :origin_controller
    @origin_action     = prepare_param :origin_action
    render_partial
  end

  # Logon with valid master password and get JWT
  # Failed attempts are throttled per client and additionally for all clients together to slow down brute force attacks.
  # The global throttling also catches attackers who use many different client addresses.
  # No sleep is used here because that would block a Puma thread for the whole delay
  # and allow to exhaust the thread pool with a few wrong passwords.
  @@master_password_failures = {}                                               # client address => { count: Integer, blocked_until: Time }
  @@master_password_global_failures = []                                        # Time of failed attempts of all clients within MASTER_PASSWORD_GLOBAL_PERIOD
  @@master_password_global_blocked_until = Time.at(0)
  @@master_password_failures_mutex = Mutex.new
  MASTER_PASSWORD_FREE_ATTEMPTS         = 3                                     # Number of failed attempts before the delay starts, allows mistyping without penalty
  MASTER_PASSWORD_MAX_BLOCK_SECONDS     = 300                                   # Upper limit for the exponential delay between two attempts
  MASTER_PASSWORD_GLOBAL_FREE_ATTEMPTS  = 20                                    # Number of failed attempts of all clients within MASTER_PASSWORD_GLOBAL_PERIOD before the global delay starts
  MASTER_PASSWORD_GLOBAL_PERIOD         = 1.hour
  def admin_logon
    origin_controller = prepare_param :origin_controller
    origin_action     = prepare_param :origin_action

    blocked_seconds = master_password_blocked_seconds
    if blocked_seconds > 0                                                      # Reject without even looking at the password
      Rails.logger.warn('AdminController.admin_logon') { "Throttled master password attempt from #{master_password_client_address}, blocked for further #{blocked_seconds} seconds" }
      show_popup_message("Too many failed attempts to enter the master password.\nPlease wait #{blocked_seconds} seconds before trying again.")
      return
    end

    master_password     = Encryption.decrypt_browser_password(params[:encrypted_master_password])
    configured_password = Panorama::Application.config.panorama_master_password

    # secure_compare is used instead of == to not leak the password by the runtime of the comparison
    if !configured_password.nil? && ActiveSupport::SecurityUtils.secure_compare(master_password.to_s, configured_password)
      register_master_password_success
      expire_time = 8.hours.from_now
      token = JWT.encode({exp: expire_time.to_i, jti: SecureRandom.uuid}, jwt_secret, 'HS256') # jti allows server side revocation at logout
      cookies[:master] = secure_cookie_options(value: token, expires: expire_time)
      redirect_to url_for(controller: origin_controller,
                          action:     origin_action,
                          :params     => {browser_tab_id: @browser_tab_id },
                          :method     => :post
                  )
    else
      cookies.delete :master                                                   # remove the invalid cookie
      register_master_password_failure
      show_popup_message('Wrong value entered for master password')
    end
  end

  def admin_logout
    revoke_admin_jwt                                                            # Token becomes invalid even if a copy of the cookie exists
    cookies.delete :master
    render html: "<script type='text/javascript'>#{build_main_menu_js_code}</script>".html_safe
  end

  def show_log_level
    return if force_login_if_admin_jwt_not_valid                                # Ensure valid authentication and suppress double rendering in tests
    @log_level = @@log_level_aliases[Rails.logger.level]
    render_partial
  end

  def set_log_level
    return if force_login_if_admin_jwt_not_valid                                # Ensure valid authentication and suppress double rendering in tests
    log_level = prepare_param :log_level                                        # DEBUG, ERROR etc.
    # Rails.logger.level = "Logger::#{log_level}".constantize
    Rails.logger.level = log_level.downcase.to_sym
    msg = "Log level of Panorama server process set to #{log_level}"
    Rails.logger.warn('AdminController.set_log_level') { msg }
    render js: "show_status_bar_message('#{my_html_escape(msg)}')"
  end

  def show_usage_history
    return if force_login_if_admin_jwt_not_valid                                # Ensure valid authentication and suppress double rendering in tests
    file = UsageInfo.file_for_read

    months = {}
    begin
      while true do
        recs = file.readline.split    # Einzelne Felder in Array
        ip         = recs[0]
        db         = recs[1]
        month      = recs[2]
        controller = recs[3]
        action     = recs[4]

        if months[month]
          months[month][:Requests] = (months[month][:Requests]) +1
          months[month][:Databases][db]           = months[month][:Databases][db]           ? (months[month][:Databases][db]) +1           : 1
          months[month][:Clients][ip]             = months[month][:Clients][ip]             ? (months[month][:Clients][ip]) +1             : 1
          months[month][:Controllers][controller] = months[month][:Controllers][controller] ? (months[month][:Controllers][controller]) +1 : 1
          months[month][:Actions][action]         = months[month][:Actions][action]         ? (months[month][:Actions][action]) +1         : 1
        else
          months[month] = {:Requests     => 1,
                           :Databases    => { db         => 1},
                           :Clients      => { ip         => 1},
                           :Controllers  => { controller => 1},
                           :Actions      => { action     => 1},
          }
        end
      end
    rescue EOFError
      # Do nothing
    ensure
      file.close
    end

    @usage = []
    months.each do |key,value|
      value[:Month]       = key
      value[:Databases]   = value[:Databases].count
      value[:Clients]     = value[:Clients].count
      value[:Controllers] = value[:Controllers].count
      value[:Actions]     = value[:Actions].count
      value.extend SelectHashHelper
      @usage << value
    end

    render_partial
  end

  def usage_detail_sum
    return if force_login_if_admin_jwt_not_valid                                # Ensure valid authentication and suppress double rendering in tests
    @groupkey = params[:groupkey]
    @filter   = params[:filter]

    @filter = @filter.to_unsafe_h.to_h.symbolize_keys  if @filter.class == ActionController::Parameters
    raise "Parameter filter should be of class Hash or ActionController::Parameters" if @filter.class != Hash

    file = UsageInfo.file_for_read
    groups = {}
    begin
      while true do
        recs = file.readline.split    # Einzelne Felder in Array
        ip         = recs[0]
        db         = recs[1]
        month      = recs[2]
        controller = recs[3]
        action     = recs[4]
        rec = {:Database   => db,
               :IP_Address => ip,
               :Month      => month,
               :Controller => controller,
               :Action     => action
        }

        groupvalue = rec[@groupkey.to_sym]                     # Konkreter Wert des Gruppierungs-Feldes für diesen Record
        filtered = true
        @filter.each do |key, value|                    # Iteration ueber alle zu filternden Felder
          filtered = false if rec[key.to_sym] != value     # Ausfiltern wenn Filterattribut != Wert in aktueller Zeile
        end

        if filtered
          if groups[groupvalue]
            groups[groupvalue][:Requests] = (groups[groupvalue][:Requests]) +1
            groups[groupvalue][:Databases][db]           = groups[groupvalue][:Databases][db]           ? (groups[groupvalue][:Databases][db]) +1           : 1
            groups[groupvalue][:Clients][ip]             = groups[groupvalue][:Clients][ip]             ? (groups[groupvalue][:Clients][ip]) +1             : 1
            groups[groupvalue][:Controllers][controller] = groups[groupvalue][:Controllers][controller] ? (groups[groupvalue][:Controllers][controller]) +1 : 1
            groups[groupvalue][:Actions][action]         = groups[groupvalue][:Actions][action]         ? (groups[groupvalue][:Actions][action]) +1         : 1
          else
            groups[groupvalue] = {:Requests     => 1,
                                  :Databases    => { db         => 1},
                                  :Clients      => { ip         => 1},
                                  :Controllers  => { controller => 1},
                                  :Actions      => { action     => 1},
            }
          end
        end
      end
    rescue EOFError
    ensure
      file.close
    end

    @usage = []
    groups.each do |key,value|
      value[:Groupkey]    = key
      value[:Databases]   = value[:Databases].count
      value[:Clients]     = value[:Clients].count
      value[:Controllers] = value[:Controllers].count
      value[:Actions]     = value[:Actions].count
      value.extend SelectHashHelper
      @usage << value
    end

    render_partial
  end

  def usage_single_record
    return if force_login_if_admin_jwt_not_valid                                # Ensure valid authentication and suppress double rendering in tests
    @filter   = params[:filter]
    file = UsageInfo.file_for_read
    @recs = []
    begin
      while true do
        recs = file.readline.split    # Einzelne Felder in Array
        ip         = recs[0]
        db         = recs[1]
        month      = recs[2]
        controller = recs[3]
        action     = recs[4]
        ts         = recs[5]
        url        = recs[6]
        rec = {:Database   => db,
               :IP_Address => ip,
               :Month      => month,
               :Controller => controller,
               :Action     => action,
               :Timestamp  => ts,
               :URL        => url
        }

        filtered = true
        @filter.each do |key, value|                    # Iteration ueber alle zu filternden Felder
          filtered = false if rec[key.to_sym] != value     # Ausfiltern wenn Filterattribut != Wert in aktueller Zeile
        end

        if filtered
          rec.extend SelectHashHelper
          @recs << rec
        end
      end
    rescue EOFError
    ensure
      file.close
    end

    render_partial
  end

  def ip_info
    return if force_login_if_admin_jwt_not_valid                                # Ensure valid authentication and suppress double rendering in tests
    ip_address = params[:ip_address]

    # Check if valid IP address to avoid execution of arbitrary commands
    IPAddr.new(ip_address) rescue raise "Invalid IP address given"

    output = "<h3>Info for IP-address #{ip_address}</h3>
<h4>nslookup:</h4>
#{my_html_escape `nslookup #{ip_address} `}
<h4>nmblookup -A:</h4>
#{my_html_escape `nmblookup -A #{ip_address} `}
    ".html_safe

    respond_to do |format|
      format.html {render :html => output}
    end
  end

  def connection_pool
    return if force_login_if_admin_jwt_not_valid                                # Ensure valid authentication and suppress double rendering in tests
    render_partial
  end

  def client_info_store_sizes
    return if force_login_if_admin_jwt_not_valid                                # Ensure valid authentication and suppress double rendering in tests
    @locate_array = []
    @global_result = ClientInfoStore.instance.get_elements_count
    @result = ClientInfoStore.instance.get_client_info_store_elements(get_decrypted_client_key)
    render_partial :client_info_detail
  end

  def client_info_detail
    return if force_login_if_admin_jwt_not_valid                                # Ensure valid authentication and suppress double rendering in tests
    @locate_array = params[:locate_array].values
    @cache_key = params[:cache_key]

    @result = ClientInfoStore.instance.get_client_info_store_elements(get_decrypted_client_key, @locate_array)
    render_partial :client_info_detail
  end

  def browser_tab_ids
    return if force_login_if_admin_jwt_not_valid                                # Ensure valid authentication and suppress double rendering in tests
    render html: JSON.pretty_generate(ClientInfoStore.read_for_client_key(get_decrypted_client_key,:browser_tab_ids)).gsub(/\n/, "<br/>").gsub(/ /, '&nbsp;').html_safe
  end

  private

  # Address of the client for throttling of master password attempts.
  # X-Forwarded-For is evaluated only if the request comes from a proxy configured in PANORAMA_TRUSTED_PROXIES,
  # because any client can send this header. request.remote_ip is not used: it accepts X-Forwarded-For from every client.
  # @return [String] IP address of the client
  def master_password_client_address
    trusted_proxies = Panorama::Application.config.panorama_trusted_proxy_ranges || []
    trusted = proc do |ip|
      trusted_proxies.any? { |range| range.include?(ip) rescue false }      # rescue for invalid addresses in X-Forwarded-For
    end

    address = request.remote_addr
    return address unless trusted.call(address)

    # Walk the chain from the nearest proxy to the client, the first address that is not a trusted proxy is the client
    (request.forwarded_for || []).reverse_each do |ip|
      address = ip
      return address unless trusted.call(address)
    end
    address                                                                     # all entries are trusted proxies, use the most distant one
  end

  # Remaining seconds the client has to wait before the next master password attempt is accepted
  # @return [Integer] 0 if the next attempt is allowed right now
  def master_password_blocked_seconds
    client_address = master_password_client_address
    @@master_password_failures_mutex.synchronize do
      now = Time.now
      entry = @@master_password_failures[client_address]
      client_remaining = entry.nil? ? 0 : (entry[:blocked_until] - now).ceil
      global_remaining = (@@master_password_global_blocked_until - now).ceil
      [client_remaining, global_remaining, 0].max
    end
  end

  # Remove the throttling for the client after a successful logon
  def register_master_password_success
    client_address = master_password_client_address
    @@master_password_failures_mutex.synchronize do
      @@master_password_failures.delete(client_address)
    end
  end

  # Count the failed attempt and block the client for an exponentially growing period.
  # If the failed attempts of all clients exceed MASTER_PASSWORD_GLOBAL_FREE_ATTEMPTS within MASTER_PASSWORD_GLOBAL_PERIOD,
  # all clients are blocked for an exponentially growing period.
  def register_master_password_failure
    client_address = master_password_client_address
    @@master_password_failures_mutex.synchronize do
      now = Time.now
      # Drop outdated entries so the Hash cannot grow unlimited by requests with many client addresses
      @@master_password_failures.delete_if { |_ip, e| e[:blocked_until] < now - 1.hour }

      entry = @@master_password_failures[client_address] || { count: 0 }
      entry[:count] += 1
      entry[:blocked_until] = now + master_password_delay(entry[:count], MASTER_PASSWORD_FREE_ATTEMPTS).seconds
      @@master_password_failures[client_address] = entry

      @@master_password_global_failures.reject! { |t| t < now - MASTER_PASSWORD_GLOBAL_PERIOD }
      @@master_password_global_failures << now
      global_delay = master_password_delay(@@master_password_global_failures.count, MASTER_PASSWORD_GLOBAL_FREE_ATTEMPTS)
      if global_delay > 0
        @@master_password_global_blocked_until = now + global_delay.seconds
        Rails.logger.warn('AdminController.register_master_password_failure') { "#{@@master_password_global_failures.count} failed master password attempts within #{MASTER_PASSWORD_GLOBAL_PERIOD.inspect}, all clients blocked for #{global_delay} seconds" }
      end
    end
  end

  # The first attempts are not delayed at all, after that the delay doubles with every further attempt
  # @param [Integer] count number of failed attempts
  # @param [Integer] free_attempts number of attempts without delay
  # @return [Integer] delay in seconds
  def master_password_delay(count, free_attempts)
    count <= free_attempts ? 0 : [2 ** (count - free_attempts), MASTER_PASSWORD_MAX_BLOCK_SECONDS].min
  end
end
