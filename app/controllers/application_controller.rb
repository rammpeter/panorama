# encoding: utf-8

require 'cgi'                                           # for unescapeHTML
require 'exception_helper'


class ApplicationController < ActionController::Base

  include ActionView::Helpers::JavaScriptHelper                                 # u.a. zur Nutzung von escape_javascript(j) im Controllern
  include ApplicationHelper # Erweiterung der Controller um Helper-Methoden des GUI's


  # Prevent CSRF attacks by raising an exception.
  # For APIs, you may want to use :null_session instead.
  # cross site scripting verhindern, ausser fuer Tests
  protect_from_forgery with: :exception unless Rails.env.test?

  # content security policy is defined in config/initializers/content_security_policy.rb
  # get request-specific nonce to allow inline script in templates
  def csp_nonce
    request.content_security_policy_nonce
  end

  # Actions that may be requested from foreign sites, e.g. by a link or bookmark in another web page.
  # All other actions are rejected for cross-site requests by reject_cross_site_request.
  CROSS_SITE_ENTRY_POINTS = {
    'env' => %w[index],
  }.freeze

  prepend_before_action :reject_cross_site_request                              # first filter, before DB connect etc.
  before_action :set_session_cookie_secure
  before_action :begin_request # , :except -Liste wird direkt in begin_request gehandelt
  after_action  :after_request

  rescue_from Exception, with: :global_exception_handler

  # Abfangen aller Exceptions während Verarbeitung von Controller-Actions
  def global_exception_handler(exception)
    PanoramaConnection.destroy_connection                                       # Ensure next requests gets new database connection after exception
    ThreadLocalStorage.reset

    if exception.is_a?(ActionController::InvalidAuthenticityToken)
      # Session cookie (incl. CSRF token) expired after MAX_SESSION_LIFETIME_AFTER_LAST_REQUEST of inactivity
      # or was lost otherwise, so the CSRF token in the page's meta tag no longer matches
      exception = PopupMessageException.new("Your browser session has expired or become invalid (e.g. after #{Panorama::MAX_SESSION_LIFETIME_AFTER_LAST_REQUEST.inspect} of inactivity).\nPlease reload the page in your browser to start a new session.", exception)
    end

    @exception = exception                                                      # Sichtbarkeit im template
    @request   = request

    location = @request.parameters['controller'] ? "#{@request.parameters['controller'].camelize}Controller#{"##{@request.parameters['action']}" if @request.parameters['action']} " : ''
    Rails.logger.error('ApplicationController.global_exception_handler') { "#{location}#{@exception.class.name} : #{@exception.message}" }
    ExceptionHelper.log_exception_backtrace(@exception, Rails.env.test? ? nil : 40)

    if performed?                                                               # Render already called in action?, Suppress DoubleRenderError
      Rails.logger.error('ApplicationController.global_exception_handler') { "#{@exception.class} #{@exception.message} raised!\nAction has already rendered, so error cannot be shown as HTML-result with status 500" }
    else
      if @exception.instance_of? PopupMessageException
        render partial: 'application/popup_exception_message', status: 500 # Show message only without status etc.
      else
        render partial: 'application/error_message', status: 500
      end
    end
  end

  @@METHODS_WITHOUT_DB_CONNECTION = {
    env: [:index, :get_browser_nonce, :get_tnsnames_content, :set_locale, :set_database_by_params, :set_database_by_id],
    admin: [ :browser_tab_ids, :client_info_detail, :client_info_store_sizes, :connection_pool, :ip_info, :show_usage_history, :usage_detail_sum, :usage_single_record],
    panorama_sampler: [:monitor_sampler_status]
  }

  # Mark the session cookie as secure if the request came by HTTPS, like secure_cookie_options for the other cookies
  # The session options are request specific, so plain HTTP remains usable
  def set_session_cookie_secure
    request.session_options[:secure] = true if request.ssl?
  end

  # Ausführung vor jeden Request
  def begin_request
    check_params_4_vulnerability(params)

    begin
      I18n.locale = get_locale(default: 'en')                                   # fuer laufende Action Sprache aktivieren
    rescue StandardError
      I18n.locale = 'en'                                                        # wenn Problem bei Lesen des Cookies auftreten, dann Default verwenden
    # get_decrypted_client_key raises Exception (not StandardError) by ExceptionHelper.reraise_extended_exception
    # if the client_key cookie is not decryptable (e.g. new secret_key_base after restart). The cookies are deleted then,
    # so EnvController#index creates new ones in the same request instead of showing an error.
    rescue Exception => e
      Rails.logger.warn('ApplicationController.begin_request') { "Locale set to default 'en' after #{e.class}: #{e.message}" }
      I18n.locale = 'en'                                                        # wenn Problem bei Lesen des Cookies auftreten, dann Default verwenden
    end

    if Rails.env.test?
      @browser_tab_id = 1                                                       # Use browser_tab_id 1 for test instead of param
    else
      @browser_tab_id = params[:browser_tab_id]
    end
    @browser_tab_id = nil if @browser_tab_id == ''
    @browser_tab_id = @browser_tab_id.to_i unless @browser_tab_id.nil?

    # Ausschluss von Methoden, die keine DB-Connection bebötigen
    # Präziser before_filter mit Test auf controller
    if (@@METHODS_WITHOUT_DB_CONNECTION[controller_name.to_sym]&.include?(action_name.to_sym))
      return
    end

    raise "URL-parameter 'browser_tab_id' missing for request with controller = #{controller_name}, action = #{action_name}.\nPlease report error to administrator." if @browser_tab_id.nil?
    raise PopupMessageException.new("Your browser session has expired!\nPlease reload the page in browser and start again!") if session.empty? && !Rails.env.test?

    begin
      current_database = get_current_database
      unless current_database
        Rails.logger.error('ApplicationController.begin_request') { "current_database is nil for controller = '#{controller_name}', action = '#{action_name}'" }
        raise PopupMessageException.new('No current DB connect info set! Please reconnect to DB!')
      end
      set_connection_info_for_request(current_database)
    rescue StandardError => e                                                   # Problem bei Zugriff auf verschlüsselte Cookies
      Rails.logger.error('ApplicationController.begin_request') { "Error '#{e.message}' occurred" }
      ExceptionHelper.log_exception_backtrace(e)
      raise "Error '#{e.message}' occurred. Please close browser session and start again!"
    end

    raise PopupMessageException.new(t(:application_connection_no_db_chosen, default: 'No DB chosen! Please connect to DB by link in right upper corner. (Browser-cookies are required)')) if current_database.nil?

    current_database.symbolize_keys! if current_database.class.name == 'Hash'   # Sicherstellen, dass Keys wirklich symbole sind. Bei Nutzung Engine in App erscheinen Keys als Strings

    # Letzten Menü-aufruf festhalten z.B. für Hilfe
    client_info_data = {}
    # Controller and action are used to build JS code in EnvController#repeat_last_menu_action, so accept only plain identifiers.
    # Both are accepted only together to not store a pair which doesn't belong together.
    if valid_menu_identifier?(params[:last_used_menu_controller]) && valid_menu_identifier?(params[:last_used_menu_action])
      last_used_menu_controller = params[:last_used_menu_controller]
      last_used_menu_action     = params[:last_used_menu_action]
    end
    client_info_data[:last_used_menu_controller]  = last_used_menu_controller   if last_used_menu_controller
    client_info_data[:last_used_menu_action]      = last_used_menu_action       if last_used_menu_action
    client_info_data[:last_used_menu_caption]     = params[:last_used_menu_caption]     if params[:last_used_menu_caption]
    client_info_data[:last_used_menu_hint]        = params[:last_used_menu_hint]        if params[:last_used_menu_hint]
    client_info_data[:last_request]               = Time.now                    # Time of last request, used for housekeeping
    ClientInfoStore.write_to_browser_tab_client_info_store(get_decrypted_client_key,  @browser_tab_id, client_info_data)

    # Protokollieren der Aufrufe in lokalem File
    real_controller_name = last_used_menu_controller ? last_used_menu_controller : controller_name
    real_action_name     = last_used_menu_action     ? last_used_menu_action     : action_name

    UsageInfo.write_record(request, real_controller_name, real_action_name, get_current_database[:tns])
    add_statusbar_message(params[:statusbar_message]) if params[:statusbar_message]
  end

  # Aktivitäten nach Requestbearbeitung
  def after_request
    PanoramaConnection.release_connection # Free DB connection
  end

  # Allowed targets for create_blank_tab / exec_in_blank_tab: blank_controller => [blank_action, ...]
  BLANK_TAB_TARGETS = {
    'dba_history' => %w[list_ash_global_report_html list_ash_report_html list_awr_global_report_html list_awr_report_html
                        list_awr_sql_monitor_report_html list_awr_sql_report_html list_performance_hub_report],
    'dba_sga'     => %w[report_sql],
  }.freeze

  # Create a new tab at browser and execute the action defined by params
  # :blank_controller, :blank_action
  def create_blank_tab
    validate_blank_tab_target
    url = "/application/exec_in_blank_tab?#{blank_tab_query}"
    respond_to do |format|
      format.js {render :js => "window.open(#{url.to_json}, '_blank');" }   # to_json escapes quotes, backslash, <, > and &
    end
  end

  # Load the initial html content in a new tab
  def exec_in_blank_tab
    controller, action = validate_blank_tab_target
    url = "/#{controller}/#{action}?#{blank_tab_query}"

    html = "\
<html>
  <head>
    <title>Waiting for Oracle report to be generated!</title>
    <script text='javascript'>
      function isOracleReachable() {
        return new Promise(resolve => {
          const img = new Image();
          const timer = setTimeout(() => { img.src = ''; resolve(false); }, 5000);
          img.onload  = () => { clearTimeout(timer); resolve(true); };
          img.onerror = () => { clearTimeout(timer); resolve(false); };
          img.src = 'https://download.oracle.com/favicon.ico?_=' + Date.now();
        });
      }

      window.onload = function() {
        isOracleReachable().then(ok => {
          window.location.href=#{url.to_json}+'&download_oracle_com_reachable='+ok;
        });
      }
    </script>
    <style>
      html, body {
        height: 100%;
        margin: 0;
      }
      body {
        display:        grid;
        place-items:    center;   /* zentriert in beide Richtungen */
        flex-direction: column;
        font-size:      5em;
        color:          gray;
      }
    </style>
  </head>
  <body>
    <div>The Oracle report is now being generated.</div>
    <div>Please wait.</div>
  </body>
</html>"
    respond_to do |format|
      format.html {render plain: html }
    end
  end

  ####################################### only protected and private methods from here #####################################
  protected

  # Is the value a plain identifier for controller or action name?
  # @param [Object] value
  # @return [TrueClass, FalseClass]
  def valid_menu_identifier?(value)
    value.is_a?(String) && value.match?(/\A\w+\z/)
  end

  # Reject requests initiated by a foreign site, e.g. by a crafted link or form (CSRF, reflected XSS).
  # Uses the Fetch Metadata request header Sec-Fetch-Site set by the browser:
  #   same-origin:  request from a Panorama page
  #   none:         user typed URL, bookmark etc.
  #   same-site / cross-site: request from another page, rejected except for CROSS_SITE_ENTRY_POINTS
  # Requests without this header (older browsers, non-browser clients, plain HTTP where browsers don't send it) are not affected.
  def reject_cross_site_request
    fetch_site = request.headers['Sec-Fetch-Site']
    return if fetch_site.nil? || %w[same-origin none].include?(fetch_site)
    return if CROSS_SITE_ENTRY_POINTS[controller_name]&.include?(action_name)

    Rails.logger.warn('ApplicationController.reject_cross_site_request') { "Rejected #{request.method} request for #{controller_name}/#{action_name} with Sec-Fetch-Site = '#{fetch_site}' from #{request.remote_ip}, Referer = '#{request.referer}'" }
    head :forbidden
  end

  # Check blank_controller and blank_action against BLANK_TAB_TARGETS
  # @return [Array<String>] controller and action
  def validate_blank_tab_target
    controller = prepare_param :blank_controller, whitelist: BLANK_TAB_TARGETS.keys
    action     = prepare_param :blank_action,     whitelist: BLANK_TAB_TARGETS[controller] || []
    raise 'Parameters blank_controller and blank_action are required' if controller.nil? || action.nil?
    [controller, action]
  end

  # URL-encoded query string with all request parameters except routing parameters
  def blank_tab_query
    params.to_unsafe_h.except('controller', 'action').to_query
  end

  # Ausgabe der Meldungen einer Exception
  def alert_exception(exception, header = '')
    if exception
      logger.error exception.message
      ExceptionHelper.log_exception_backtrace(exception)
      message = exception.message
      message << "\n\n"
      exception.backtrace.each do |bt|
        message << bt << "\n"
      end
    else
      message = 'ApplicationController.alert: Exception = nil'
    end

    show_popup_message("#{header}\n\n#{message}")
  end

  # Ausgabe einer Popup-Message,
  # Nach Aufruf von show_popup_message muss mittels return die Verarbeitung der Controller-Methode abgebrochen werden (Vermeiden doppeltes rendern)
  def show_popup_message(message)
    Rails.logger.info('ApplicationController.show_popup_message') { "called with format #{request.format}: #{message}" }
    Rails.logger.debug('ApplicationController.show_popup_message') { "called from #{caller.select{|c| c['app/']}[1]}" }

    case request.format.to_s
    when 'test/javascript'
      respond_to do |format|
        format.js { render js: "show_popup_message('#{my_html_escape(message)}');" }
      end
    when 'text/html'
      respond_to do |format|
        format.html { render html: "<script type='text/javascript'>show_popup_message('#{my_html_escape(message)}');</script>".html_safe }
      end
    else
      raise "show_popup_message: unsupported format #{request.format}"
    end
  end

  def render_button(caption, url, html_options)
    @caption = caption
    @url = url
    @html_options = html_options
    render_partial :render_button, controller: :application
  end


  if !defined?(EVIL_PARAM_CONTENT)
    evils = []
    ['<BASE', '<BODY', '<DETAILS', '<EMBED', '<IFRAME', '<IMG', '<LINK', '<META', '<OBJECT', '<SCRIPT', '<SVG', '<VIDEO', '<STYLE'].each do |evil|
      evils << evil
      evils << evil.gsub('<', '&LT;')
    end
    EVIL_PARAM_CONTENT = evils
  end
  # Check request parameters for possibly vulnerable content / XSS
  def check_params_4_vulnerability(parameters)
    raise "ApplicationController.check_params_4_vulnerability: Wrong class '#{parameters.class}' for parameters" unless parameters.is_a?(Hash) || parameters.is_a?(ActionController::Parameters)

    check_string = proc do |param_key, param_value|
      norm_param = CGI.unescapeHTML(param_value)                                # Unescape HTML entities, replace unicode entities like &#x70; or &#112; with characters
      norm_param = norm_param.gsub(/<!--.*?-->/m, '').gsub(/<!--.*/m, '')       # Remove HTML comments even if they are split over multiple lines or are not closed

      norm_param = norm_param
                     .upcase
                     .delete(" \t\r\n")
      # Own check for evil content
      EVIL_PARAM_CONTENT.each do |evil|
        if norm_param[evil]
          Rails.logger.error('ApplicationController.check_params_4_vulnerability'){ "Evil content detected for parameter '#{param_key}' with content '#{param_value}'"}
          raise "Not supported parameter content detected for parameter '#{param_key}'"
        end
      end
      # (?i) makes case insenitive
      if norm_param.match(/(?i)\bon\w*\s*=\s*['"]/)  # Check for event handler like onclick, onmouseover, etc.
        Rails.logger.error('ApplicationController.check_params_4_vulnerability'){ "Event handler detected for parameter '#{param_key}' with content '#{param_value}'"}
        raise "Not supported parameter content detected for parameter '#{param_key}'"
      end
    end

    parameters.keys.each do |k|
      case parameters[k].class.name
      when 'ActionController::Parameters' then check_params_4_vulnerability(parameters[k]) # nested parameters
      when 'String'                       then
        check_string.call('Parameter name', k)                                  # check parameter name for evil content
        check_string.call(k, parameters[k])                                             # check parameter value for evil content
      when 'NilClass'                     then # nothing
      when 'Array'                        then
        parameters[k].each do |p|
          case p.class.name
          when 'String'                       then check_string.call(k, p)
          when 'ActionController::Parameters' then check_params_4_vulnerability(p) # recursive check
          else
            raise "ApplicationController.check_params_4_vulnerability: Unsupported class '#{p.class}' for parameter array element '#{p}'"
          end
        end
      else
        raise "ApplicationController.check_params_4_vulnerability: Unsupported class '#{parameters[k].class}' for parameter '#{parameters[k]}'"
      end
    end
  end
end
