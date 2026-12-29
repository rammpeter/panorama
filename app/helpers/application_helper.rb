# encoding: utf-8

#require 'menu_extension_helper'
require 'panorama_connection'
require 'key_explanation_helper'
require 'ajax_helper'
require 'diagram_helper'
require 'html_helper'
require 'database_helper'
require 'slickgrid_helper'
require 'explain_application_info_helper'
require 'strings_helper'
require 'json'
require 'jwt'

# Fix uninitialized constant Application if used as engine
# require_relative '../../config/engine_config'

# Methods added to this helper will be available to all templates in the application.
module ApplicationHelper
  include KeyExplanationHelper
  include AjaxHelper
  include DiagramHelper
  include HtmlHelper
  include DatabaseHelper
  include SlickgridHelper
  include ExplainApplicationInfoHelper
  include StringsHelper

  include ActionView::Helpers::SanitizeHelper

  # Overwrite ActionView::Helpers::TranslationHelper because "%{alias}" is not replaced there for :default in Rails 6.1.1
  # Issue: https://github.com/rails/rails/issues/41380
  def t(key, **options)
    I18n.translate(key, **options)
  end

  # Setzen locale in Client_Info-Cache und aktueller Session
  def set_I18n_locale(locale)
    if !locale.nil? && ['de', 'en'].include?(locale)
      ClientInfoStore.write_for_client_key(get_decrypted_client_key,:locale, locale)
    else
      ClientInfoStore.write_for_client_key(get_decrypted_client_key,:locale, 'en')
      Rails.logger.warn(">>> I18n.locale set to 'en' because '#{locale}' is not yet supported")
    end
    @buffered_locale = nil                                                      # Sicherstellen, dass lokaler Cache neu aus FileStore gelesen wird
    I18n.locale = get_locale
  end

  # Cachen diverser Client-Einstellungen in lokalen Variablen
  def get_locale(default: nil)
    @buffered_locale = ClientInfoStore.read_for_client_key(get_decrypted_client_key,:locale, default: default) if !defined?(@buffered_locale) || @buffered_locale.nil?
    @buffered_locale
  end

  def set_current_database(current_database)
    # Transfer to Hash if it is not
    if !current_database.nil? && current_database.class != Hash
      not_hash = current_database
      current_database = {}
      not_hash.each do |key, value|
        current_database[key.to_sym] = value
      end
    end

    current_database[:query_timeout] = current_database[:query_timeout].to_i if !current_database.nil?
    ClientInfoStore.write_to_browser_tab_client_info_store(get_decrypted_client_key, @browser_tab_id, {current_database: current_database})
    set_connection_info_for_request(current_database)                           # Pin connection info for following request
  end

  def get_current_database
    ClientInfoStore.read_from_browser_tab_client_info_store(get_decrypted_client_key, @browser_tab_id, :current_database)
  end

  @@set_cached_dbid_mutex = Mutex.new                                           # make set_cached_dbid an atomic operation
  def set_cached_dbid(dbid)                                                     # Current or previous DBID of connected database
    @@set_cached_dbid_mutex.synchronize do
      Rails.logger.debug('ApplicationHelper.set_cached_dbid'){ "Chosen_dbid set = #{dbid}"}
      @buffered_dbid = nil                                                      # throw away previous value
      set_current_database(get_current_database.merge({chosen_dbid: dbid.to_i}))
    end
  end

  def get_dbid    # die originale oder nach Login ausgewählte DBID
    @buffered_dbid = get_current_database[:chosen_dbid] if !defined?(@buffered_dbid) || @buffered_dbid.nil?
    if @buffered_dbid.nil?                                                      # Should not be possible in production
      if Rails.env.test?
        Rails.logger.warn('ApplicationHelper.get_dbid'){ "get_current_database[:chosen_dbid] returns nil! Use PanoramaConnection.select_initial_dbid as workaround. get_cur rent_database = #{get_current_database}"}
        @buffered_dbid = PanoramaConnection.select_initial_dbid                 # Use workaround
        set_cached_dbid(@buffered_dbid)                                         # Cache workaround value for subsequent calls
      else
        Rails.logger.error('ApplicationHelper.get_dbid'){ "get_dbid returns nil! get_current_database = #{get_current_database}"}
        raise "ApplicationHelper.set_cached_dbid not set, see stack trace in log file for reason."
      end
    end
    @buffered_dbid
  end

  def get_db_version    # Oracle-Version
    PanoramaConnection.db_version
  end

  def get_db_version_numeric    # Oracle-Version as float with the first two digits as major and minor version
    split_version = PanoramaConnection.db_version.split('.')
    "#{split_version[0]}.#{split_version[1]}".to_f
  end

  # @return [Numeric] Difference between Panorama server client timezone and DB system timezone in days
  def client_tz_offset_days
    PanoramaConnection.client_tz_offset_hours.to_f/24
  end

  def set_cached_time_selection_start(time_selection_start)
    @buffered_time_selection_start = nil
    ClientInfoStore.write_for_client_key(get_decrypted_client_key,:time_selection_start, time_selection_start)
  end

  def get_cached_time_selection_start
    @buffered_time_selection_start = ClientInfoStore.read_for_client_key(get_decrypted_client_key,:time_selection_start) if !defined?(@buffered_time_selection_start) ||  @buffered_time_selection_start.nil?
    @buffered_time_selection_start
  end

  def set_cached_time_selection_end(time_selection_end)
    @buffered_time_selection_end = nil
    ClientInfoStore.write_for_client_key(get_decrypted_client_key,:time_selection_end, time_selection_end)
  end

  def get_cached_time_selection_end
    @buffered_time_selection_end = ClientInfoStore.read_for_client_key(get_decrypted_client_key,:time_selection_end) if !defined?(@buffered_time_selection_end) || @buffered_time_selection_end.nil?
    @buffered_time_selection_end
  end

  # Genutzt zur Anzeige im zentralen Screen
  def current_tns
    get_current_database[:tns] if get_current_database
  end

  def formattedNumber(number,                 # Auszugebende Zahl (Integer oder Float)
                      decimalCount=0,         # Anzahl Dezimalstellen
                      suppress_0_value=false   # Unterdrücken der Ausgabe bei number=0 ?
                     )
    decimal_delimiter   = numeric_decimal_separator
    thousands_delimiter = numeric_thousands_separator
    return nil if number.nil?   # Leere Ausgabe bei nil
    number = number.to_f if number.instance_of?(String) || number.instance_of?(BigDecimal)   # Numerisches Format erzwingen

    return nil if suppress_0_value && number == 0  # Leere Ausgabe bei Wert 0 und Unterdrückung Ausgabe angefordert

    return nil if number == Float::INFINITY || number.to_f.nan? # Division / 0 erlaubt in Float, bringt Infinity

    number = number.round(decimalCount) if number.instance_of?(Float) # Ueberlauf von Stellen kompensieren

    if decimalCount > 0
      decimal = number.abs-number.abs.floor  # Dezimalanteil ermitteln
      decimalCount.times do
        decimal *= 10
      end
      output = decimal_delimiter+sprintf('%.*d', decimalCount, decimal.round) # Dezimale mit Vornullen
    else
      output = '' # Keine Dezimalausgabe
    end
    stringNumber = number.abs.to_i.to_s     # mit ganzzahligem Rest weiter
    tausender = 0
    (stringNumber.length-1).downto(0) { |i|
      tausender+= 1
      if tausender > 3
        output = thousands_delimiter + output
        tausender = 1
      end
      output = stringNumber[i].chr + output 
     }
    output = '-'+output if number < 0
    output
  rescue Exception => e
    ExceptionHelper.log_exception_backtrace(e, 20)
    msg = e.message
    msg << " unsupported datatype #{number.class}" if !(number.instance_of?(Float)  || number.class.name == 'Integer' || number.class.name == 'Fixnum' || number.class.name == 'Bignum')
    raise "formattedNumber: #{msg} evaluating number=#{number} (#{number.class}), decimalCount=#{decimalCount} (#{decimalCount.class}), suppress_0_value=#{suppress_0_value} (#{suppress_0_value.class})"
  rescue
    msg = " unsupported datatype #{number.class}" if !(number.instance_of?(Float)  || number.class.name == 'Integer' || number.class.name == 'Fixnum' || number.class.name == 'Bignum')
    raise "formattedNumber: #{msg} evaluating number=#{number} (#{number.class}), decimalCount=#{decimalCount} (#{decimalCount.class}), suppress_0_value=#{suppress_0_value} (#{suppress_0_value.class})"
  end

  alias fn formattedNumber

  # Sichere Division / 0 absichern
  def secure_div(divident, divisor, factor = 1)
    return nil if divisor == 0 || divisor.nil?
    return nil if divident.nil?
    divident.to_f/(divisor * factor)
  end


  # Convert timestamp into locale-specific string
  # @param [Time] timestamp
  # @param [Symbol] format
  # @return [String]
  def localeDateTime(timestamp, format = :seconds)
    return '' if timestamp.nil?                                                 # Leere Ausgabe, wenn nil
    timestamp = timestamp.to_datetime if timestamp.class == Time                # Sicherstellen, dass vom Typ DateTime and local timezone
    case format
    when :days    then timestamp.strftime(strftime_format_with_days)
    when :seconds then timestamp.strftime(strftime_format_with_seconds)
    when :minutes then timestamp.strftime(strftime_format_with_minutes)
    when :fractions3 then timestamp.strftime(strftime_format_with_fractions3)
    when :fractions6 then timestamp.strftime(strftime_format_with_fractions6)
    else
      raise "Unknown parameter format = #{format} in localeDateTime"
    end
  end

  # Milli-Sekunden seit 1970
  def milliSec1970(timestamp)
    timestamp.strftime('%s').to_i * 1000
  end

  # Escape single quote in Javascript strings bounded with single quotes themself
  def escape_js_single_quote(org)
    return nil if org.nil?
    org.gsub(/'/, "'+String.fromCharCode(39)+'")
  end

  # Escape SQL-Syntax to be transform SQL-Statements for usage in EXECUTE IMMEDIATE etc. with ''
  def sql_escape(org_value)
    org_value.gsub(/'/, "''").gsub(/&/, "'||CHR(38)||'")
  end

  # Ermitteln prozentualen Anteil
  def percentage(single, sum)
    single && sum && sum != 0 ? single.to_f/sum*100 : 0
  end

  # switch empty param string to nil
  # @param [Symbol] param_sym The param element to extract
  # @param [Hash] options Additional options {
  #                                             default: <default_value>,
  #                                             whitelist: [Array] allowed values
  #                                          }
  def prepare_param(param_sym, **options)
    retval = params[param_sym]
    raise "prepare_param: Parameter '#{param_sym}' has value '#{retval.inspect}' which is not a String" unless retval.is_a?(String) || retval.nil?
    return options[:default] if retval.nil? || retval == ''                     # nil if no default option given
    if options[:whitelist]
      raise "prepare_param: Parameter '#{param_sym}' has value '#{retval}' which is not in whitelist #{options[:whitelist]}" unless options[:whitelist].include?(retval)
    end
    retval.strip!                                                               # Remove leading and trailing blanks
    retval
  end

  def prepare_param_int(param_sym, **options)
    retval = prepare_param(param_sym)
    return options[:default] if retval.nil?                                     # nil if no default option given
    retval.to_i
  end

  # Evaluate parameter
  # @return [Boolean] state
  def prepare_param_boolean(param_sym, **options)
    retval = prepare_param(param_sym)
    return options[:default]||false if retval.nil?                              # false if no default option given
    retval == 'true' || retval == 'TRUE' || retval == '1'
  end

  # Aufbereiten des Parameters "instance" aus Request, return nil wenn kein plausibler Wert
  def prepare_param_instance(allow_nil: false)
    retval = params[:instance].to_i
    if retval == 0
      return nil if allow_nil
      retval = nil
      retval = PanoramaConnection.instance_number unless PanoramaConnection.rac? # set valid instance number if not RAC
    end
    ClientInfoStore.write_for_client_key(get_decrypted_client_key,:instance, retval)                               # Werte puffern fuer spaetere Wiederverwendung
    retval
  end

  # use DBID from request parameter or from global session setting
  # @return [Integer] DBID
  def prepare_param_dbid
    retval = prepare_param_int :dbid
    retval = get_dbid unless retval
    raise "Error: Parameter 'dbid' required but not given for '#{controller_name}/#{action_name}'!" if retval.nil?
    retval
  end

  # requires setting of param not nil
  def require_param(param_sym)
    retval = params[param_sym]
    raise "Error: Parameter '#{param_sym}' required but not given for '#{controller_name}/#{action_name}'!" if retval.nil?
    retval
  end

  # Ermitteln der minimalen und maximalen Snap-ID zu gebenen Zeiten einer Instance
  # Format "DD.MM.YYYY HH:MI" bzw.sql_datetime_minute_mask (locale)
  # Belegt die Instance-Variablen @min_snap_id und @max_snap_id
  def get_instance_min_max_snap_id(time_selection_start, time_selection_end, instance)
    additional_where = String.new
    additional_binds = []
    if instance && instance != 0
      additional_where << ' AND Instance_Number = ?'
      additional_binds << instance
    end

    snaps = sql_select_all ["
      SELECT /* Panorama-Tool Ramm */ Min(Snap_ID) Min_Snap_ID, MAX(Snap_ID) Max_Snap_ID
      FROM   DBA_Hist_Snapshot
      WHERE  Begin_Interval_Time+#{client_tz_offset_days} >= TO_TIMESTAMP(?, '#{sql_datetime_mask(time_selection_start)}')
      AND    Begin_Interval_Time+#{client_tz_offset_days} <= TO_TIMESTAMP(?, '#{sql_datetime_mask(time_selection_end)}')
      AND    DBID            = ?
      #{additional_where}",
                            time_selection_start, time_selection_end, prepare_param_dbid].concat(additional_binds)
    no_snaps_message = "No snapshot found between #{time_selection_start} and #{time_selection_end} for instance #{instance}"

    raise no_snaps_message if snaps.length == 0
    @min_snap_id = snaps[0].min_snap_id      # Kleinste ID
    @max_snap_id = snaps[0].max_snap_id      # Groesste ID
    raise no_snaps_message unless @min_snap_id
  end

  # Generische Methode zum Fuellen von Collections
  # liefert Array mit Results
  # Aufruf z.B.: @employees = fill_collection Employee, "[Keiner]"
  # Klasse muss id und name enthalten
  def fill_default_collection(classtype, dummy_name='[Alle]', show_id=true)
    colls = []
    dummy = classtype.new :name => dummy_name
    dummy.id = nil
    colls << dummy
    dbcolls = classtype.all :order => (show_id ? 'id' : 'name')
    dbcolls.each { |d| colls << d }
    colls
  end

  # Sichern der Parameter time_selection_start und time_selection_end in session, Prüfen auf Valides Format
  def save_session_time_selection(cache_values: true)
    def check_timestamp_picture(ts)    # Test auf struktur DD.MM.YYYY HH:MM or DD.MM.YYYY HH:MM:SS
      # Test auf Identität der Trennzeichen zwischen Maske und Prüftext
      index = 0
      sql_datetime_minute_mask.split(//).each do |m|
        unless m.count 'DMYH24I:' # Maskenzeichen an Position enthält nicht einen der Werte
          raise "#{t(:application_helper_delimiter_on_pos, :default=>'Delimiter at position')} #{index} #{t(:application_helper_is_not, :default=>'is not')} '#{m}'" if ts[index,1] != m
        end
        index = index+1
      end

      daypos = sql_datetime_minute_mask.index 'DD'
      raise "#{t(:application_helper_length_error, :default=>'Length of expression')} != 16 or 19" if ts.length != 16 && ts.length != 19                      # Minute or seconds
      raise t(:application_helper_range_error_day, :default=>'Day not between 01 and 31')        if  ts[daypos,1] < '0' || ts[daypos,1] > '3' ||      # Tag
                                                      ts[daypos+1,1] < '0' || ts[daypos+1,1] > '9' ||
                                                      ts[daypos,2].to_i < 1  ||
                                                      ts[daypos,2].to_i > 31

      monthpos = sql_datetime_minute_mask.index 'MM'
      raise t(:application_helper_range_error_month, :default=>'Month not between 01 and 12')      if ts[monthpos,1] < '0' || ts[monthpos,1] > '1' ||      # Monat
                                                     ts[monthpos+1,1] < '0' || ts[monthpos+1,1] > '9' ||
                                                     ts[monthpos,2].to_i < 1  ||
                                                     ts[monthpos,2].to_i > 12

      yearpos = sql_datetime_minute_mask.index 'YYYY'
      raise t(:application_helper_range_error_year, :default=>'Year not between 1000 and 2999') if ts[yearpos,1] < '1' || ts[yearpos,1] > '2' ||      #Jahr
                                                       ts[yearpos+1,1] < '0' || ts[yearpos+1,1] > '9' ||
                                                       ts[yearpos+2,1] < '0' || ts[yearpos+2,1] > '9' ||
                                                       ts[yearpos+3,1] < '0' || ts[yearpos+3,1] > '9'

      hourpos = sql_datetime_minute_mask.index 'HH24'
      raise t(:application_helper_range_error_hour, :default=>'Hour not between 00 and 23') if ts[hourpos,1] < '0' || ts[hourpos,1] > '2' ||    # Stunde
                                                       ts[hourpos+1,1] < '0' || ts[hourpos+1,1] > '9' ||
                                                       ts[hourpos,2].to_i > 23

      minutepos = sql_datetime_minute_mask.index('MI') - 2    # HH24 verbraucht 2 stellen mehr als in Realität
      raise t(:application_helper_range_error_minute, :default=>'Minute not between 00 and 59') if ts[minutepos,1] < '0' || ts[minutepos,1] > '5' ||    # Minute
                                                       ts[minutepos+1,1] < '0' || ts[minutepos+1,1] > '9' ||
                                                       ts[minutepos,2].to_i > 59

      if ts.length == 19                                                        # Timestamp contains seconds as last section
        second_pos = 17
        raise t(:application_helper_range_error_second, :default=>'Second not between 00 and 59') if ts[second_pos,1] < '0' || ts[second_pos,1] > '5' ||    # Second
            ts[second_pos+1,1] < '0' || ts[second_pos+1,1] > '9' ||
            ts[second_pos,2].to_i > 59
      end
      ts                                                                        # Function Return-wert
    rescue Exception => e
      raise "#{t(:application_helper_ts_invalid_format, :default=>'Invalid format of timestamp')} '#{ts}'. #{t(:application_helper_ts_expected, :default=>'Expected is')} '#{human_datetime_minute_mask}'! Problem: #{e.message}"
    end

    raise "Parameter 'time_selection_start' missing in hash 'params'" unless params[:time_selection_start]
    raise "Parameter 'time_selection_end' missing in hash 'params'"   unless params[:time_selection_end]
    @time_selection_start = params[:time_selection_start].rstrip.gsub(/\u2011/, '-')  # replace unbreakable hyphen with '-'
    @time_selection_end   = params[:time_selection_end].rstrip.gsub(/\u2011/, '-')    # replace unbreakable hyphen with '-'

    if @time_selection_start && @time_selection_start != '' && cache_values
      set_cached_time_selection_start(check_timestamp_picture(@time_selection_start))
    end
    if @time_selection_end && @time_selection_end != '' && cache_values
      set_cached_time_selection_end(check_timestamp_picture(@time_selection_end))
    end
    # Check if endtime is greater than starttime
    if Time.parse(@time_selection_end) < Time.parse(@time_selection_start)
      raise PopupMessageException.new t(:start_end_time_swapped,
              default:              'End time (%{time_selection_end}) should be later than start time (%{time_selection_start})',
              time_selection_start: @time_selection_start,
              time_selection_end:   @time_selection_end
            )
    end
  end

  # Vorbelegung fuer Eingabefeld
  def default_time_selection_start
    if get_cached_time_selection_start && get_cached_time_selection_start != ''
      # Remove the seconds part from time sting if they are there
      get_cached_time_selection_start.sub(/(\d{2}:\d{2}):\d{2}\z/, '\1')
    else
      "#{Date.today.strftime(strftime_format_with_days)} 00:00"
    end
  end

  # Vorbelegung fuer Eingabefeld
  def default_time_selection_end
    if get_cached_time_selection_end && get_cached_time_selection_end != ''
      # Remove the seconds part from time sting if they are there
      get_cached_time_selection_end.sub(/(\d{2}:\d{2}):\d{2}\z/, '\1')
    else
      "#{Date.today.strftime(strftime_format_with_days)} 13:00"
    end
  end



  # Schnell zu selektierende Information zu Wait Event-Parametern
  def quick_wait_params_info(event, p1, p1text, p1raw, p2, p2text, p2raw, p3, p3text, p3raw)
    def get_wait_stat_class_name(id)  # Ermitteln WaitStat aus x. Position nach Class-ID
      return '' unless id
      id = id.to_i
      unless defined?(@block_classes)                                           # Klassenvariable einmalig mit Daten befüllen wenn leer
        @block_classes = {}
        sql_select_all('SELECT /* Panorama-Tool Ramm */ RowNum, class ClassName FROM v$WaitStat').each do |w|
          @block_classes[w.rownum.to_i] = w.classname
        end
      end

      addition = String.new

      if id > 19  # Undo-Segemnt mit in ID
        undo_segment = ((id-15)/2).to_i  # ID = 2 * Undo-Segment + 15
        id = id - (undo_segment-1)*2 # Verbleibende ID 17, 18
        addition = "Undo-Segment=#{undo_segment}"
      end
      "Block-Class=#{id} (#{@block_classes[id]}) #{addition}"
    end


    result = nil # Default

    if (event && event.include?('gc ') || event == 'buffer busy waits'
       ) && (p3text == 'id#' || p3text == 'class#')
      class_id = case p3text
                   when 'id#' then p3 % 65536
                   when 'class#' then p3
                   else
                     nil
      end
      result = get_wait_stat_class_name(class_id)
    end
    result
  end

  # Cachen von gekürzten SQL-Texten zu SQL-ID's
  def get_cached_sql_shorttext_by_sql_id(sql_id)
    # optional Lebensdauer des Caches mit Option  :expires_in => 5.minutes setzen
    Rails.cache.fetch("SQLShortText_#{sql_id}") {get_sql_shorttext_by_sql_id(sql_id)}
  end

  # Add string to status-bar-message
  # @param [String] message
  def add_statusbar_message(message)
    @statusbar_message = String.new if !defined?(@statusbar_message) || @statusbar_message.nil?
    @statusbar_message << "\n" if @statusbar_message.length > 0
    @statusbar_message << message
  end

  # Add an message that is shown in addition after rendering the regular result
  # @param [String] message
  def add_popup_message(message)
    @popup_message = String.new if !defined?(@popup_message) || @popup_message.nil?
    @popup_message << "\n\n" if @popup_message.length > 0
    @popup_message << message
   end


  # Rendern des Templates für Action, optionale mit Angabe des Partial-Namens wenn von Action abweicht
  # @param [Symbol] partial_name Name of partial file (beginning with _)
  # @param [Hash] options
  #    :additional_javascript_string  = js-text
  #    :hide_status_bar               = true
  #    :controller                    = controller for partial
  def render_partial(partial_name = nil, options = {})
    raise "render_partial: options should of class Hash, not #{options.class}" unless options.class == Hash

    partial_name = self.action_name if partial_name.nil?
    render_internal(params[:update_area], controller_name, partial_name, options)
  end

  # Eigentliche Durchführung des renderns, auch genutzt von env_controller.render_menu_action
  def render_internal(update_area, controller, partial, options = {})
    raise "render_internal: options should of class Hash, not #{options.class}" unless options.class == Hash

    additional_javascript_string = options[:additional_javascript_string]
    additional_javascript_string = "hide_status_bar(); #{additional_javascript_string}" if options[:hide_status_bar]
    additional_javascript_string = "show_status_bar_message('#{my_html_escape(@statusbar_message)}'); #{additional_javascript_string}" if defined?(@statusbar_message) && !@statusbar_message.nil? && @statusbar_message.length > 0
    additional_javascript_string = "show_popup_message('#{my_html_escape(@popup_message)}'); #{additional_javascript_string}" if defined?(@popup_message) && !@popup_message.nil? && @popup_message.length > 0

    respond_to do |format|
      format.js {
        raise "render_internal js should not be called"
        #render :js => "$('##{update_area}').html('#{escape_javascript(render_to_string :partial=>"#{controller}/#{partial}")
        #
        #                                                         .gsub(/§SINGLE_QUOTE§/, "#{92.chr}#{92.chr}#{92.chr}#{92.chr}x27")
        #                                                    }'); #{additional_javascript_string}"
      }
      format.html {
        partial_controller_name = options[:controller] ? options[:controller] : controller

        if additional_javascript_string.nil?
          render(:partial=>"#{partial_controller_name}/#{partial}")                          # don't store rendered document as string
        else
          rendered_document = render_to_string :partial=>"#{partial_controller_name}/#{partial}"
          rendered_document << "<script type='text/javascript'>#{additional_javascript_string}</script>".html_safe
          render :html => rendered_document
        end
      }
    end
  end

#  # Rücksetzen des Zählers bei Neuanmeldung
#  def initialize_unique_area_id
#    write_to_client_info_store(:request_counter, 0)
#  end

  # Eindeutigen Bezeichner fuer DIV-ID in html-Struktur
  $unique_area_id_mutex = Mutex.new   if !defined? $unique_area_id_mutex        # Ensure that parallel requests get unique identifier
  $unique_area_id_request_counter = 0 if !defined? $unique_area_id_request_counter
  def get_unique_area_id
    $unique_area_id_mutex.synchronize do
      $unique_area_id_request_counter += 1
      "a#{$unique_area_id_request_counter}"
    end
  end


  # Umwandeln des String so, dass er bei Darstellung in html auch an Kommas umgebrochen werden kann
  def convert_word_wrap_comma(origin)
    # Erst alle html-Fehlinterpretationen in origin esacapen, dann MiniSpace einfuegen und html_safe setzen, damit nächster Escape durch <%= nicht mehr stattfindet
    my_html_escape(origin).gsub(/,/, ',<wbr>').html_safe    # Komma erweitert um Space mit breite 0, an dem bei word_wrap: brake_word trotzdem umgebrochen werden soll
    #my_html_escape(origin).gsub(/,/, ',&#8203;').html_safe    # Komma erweitert um Space mit breite 0, an dem bei word_wrap: brake_word trotzdem umgebrochen werden soll
  end

  # Alias-Bezeichnung für Alle in Combobox
  def all_dropdown_selector_name
    "[ #{t(:all, :default=>'All')} ]"
  end

  # create texarea and CodeMirror object
  def render_code_mirror(text, cm_options: {}, options: {})
    id = get_unique_area_id
    output = String.new
    #output << ActionView::Helpers::FormTagHelper.text_area_tag(id, text)
    output << "<textarea id=\"#{id}\" name=\"#{id}\">#{ERB::Util.html_escape(text)}</textarea>\n"
    output << "<script type=\"text/javascript\">\ncode_mirror_from_textarea(\"#{id}\", #{cm_options.to_json}, #{options.to_json});"
    output << options[:additional_javascript_string] if options[:additional_javascript_string]
    output << "</script>\n"
    output.html_safe
  end

  # request parameter for later recreation of view
  # as array entry for render_page_caption
  # May not contain '
  def get_recall_params_info_for_render_page_caption
    {
        :name =>       :recall_params_info,
        :caption =>    t(:addition_copy_recall_params_caption, :default=>'Copy request parameters to clipboard'),
        :hint =>       t(:addition_copy_recall_params_hint, :default=>"Copy request parameter to clipboard which allows you to reconstruct/replay this page later\nCall menu 'Spec. additions / Execute with given parameters' and paste this info to reconstruct your page at later time."),
        :icon_class => 'cui-copy',
        show_icon_in_caption: true,
        :action =>     "copy_to_clipboard(#{request.parameters.except(:update_area, :browser_tab_id).to_json.to_json});  show_popup_message('#{t(:addition_copy_recall_params_answer, :default=>"Current request parameters are copied to clipboard.\nUse menu \"Spec. additions / Execute with given parameters\" to paste this parameters")}');"
    }
  end

  # Accessed by PanoramaConnection within request
  def set_connection_info_for_request(current_database)
    ThreadLocalStorage.set_connection_info_for_request(current_database.merge(
        :client_salt              => cookies[:client_salt],
        :current_controller_name  => controller_name,
        :current_action_name      => action_name
    ))
  end

  # Helper fuer Ausführung SQL-Select-Query,
  # @param sql [String] mit Statement oder Array mit Statement und Bindevariablen
  # @param modifier [Proc]  für Anwendung auf die fertige Row
  # @param query_name [String] Name des Queries, wird in Logfile ausgegeben
  # @param convert_tz [Boolean] true, wenn Zeitstempel in lokale Zeitzone umgewandelt werden sollen
  # @return [Array] of Hash mit Columns des Records
  def sql_select_all(sql, modifier: nil, query_name: 'sql_select_all', convert_tz: true)   # Parameter String mit SQL oder Array mit SQL und Bindevariablen
    PanoramaConnection.sql_select_all(sql, modifier: modifier, query_name: query_name, convert_tz: convert_tz)
  end

  # Analog sql_select all, jedoch return ResultIterator mit each-Method
  # liefert Objekt zur späteren Iteration per each, erst dann wird SQL-Select ausgeführt (jedesmal erneut)
  # Parameter: sql = String mit Statement oder Array mit Statement und Bindevariablen
  #            modifier = proc für Anwendung auf die fertige Row
  def sql_select_iterator(sql, modifier: nil, query_name: 'sql_select_iterator', convert_tz: true)
    PanoramaConnection.sql_select_iterator(sql, modifier: modifier, query_name: query_name, convert_tz: convert_tz)
  end

  # Select exactly the first line of a result
  # @param [String, Array] sql The sql with optional bind parameters
  # @param [String] query_name The name for log output
  # @param [Boolean] convert_tz Should the time zone of date or time values be converted to the browser client timezone
  # @return [Hash,nil]
  def sql_select_first_row(sql, query_name: 'sql_select_first_row', convert_tz: true)
    PanoramaConnection.sql_select_first_row(sql, query_name: query_name, convert_tz: convert_tz)
  end

  # Select genau einen Wert der ersten Zeile des Result
  def sql_select_one(sql, query_name = 'sql_select_one')
    PanoramaConnection.sql_select_one(sql, query_name: query_name)
  end

  # Render a SlickGrid for a single table or view
  # @param [String] owner Name of the owner if not SYS
  # @param [String] object_name Name of table or view
  # @param [String] filter SQL-Where-Clause without 'WHERE' for filtering the table content, optional
  # @param [Array] binds Array of bind variables for filter, optional
  # @param [String] caption
  # @param [Array] exclude_columns The column names to exclude
  # @param [Integer] max_height The maximum height of the grid in pixel
  # @return [String] the html output for the grid
  def render_single_table_grid(owner: 'SYS', object_name:, filter: nil, binds: [], caption: nil, exclude_columns: [], max_height: 450)
    sql = "SELECT * FROM #{dba_or_cdb(object_name)}".dup
    unless filter.nil? || filter.strip == ''
      sql << " WHERE #{filter}"
    end
    result = sql_select_iterator([sql].concat(binds))

    columns = sql_select_all ["SELECT LOWER(tc.Column_Name) Column_Name, tc.Data_Type, cc.Comments
                               FROM   DBA_Tab_Columns tc
                               LEFT JOIN DBA_Col_Comments cc ON cc.Owner = tc.Owner AND cc.Table_Name = tc.Table_Name AND cc.Column_Name = tc.Column_Name
                               WHERE tc.Owner = UPPER(?) AND tc.Table_Name = UPPER(?)
                               ORDER BY tc.Column_ID", owner, object_name]

    column_options = []
    exclude_columns.map!(&:downcase)
    columns.each do |column|
      unless exclude_columns.include?(column.column_name)
        co = { caption: column.column_name.capitalize.gsub("_", " "), title: column.comments}
        co[:data] = case
                    when column.data_type == 'NUMBER' then
                      proc{|rec| fn(rec[column.column_name])}
                    when column.data_type == 'DATE' || column.data_type == 'TIMESTAMP' then
                      proc{|rec| localeDateTime(rec[column.column_name])}
                    else
                      proc{|rec| rec[column.column_name]}
                    end
        column_options << co
      end
    end

    filter.gsub!("?") { binds.shift }
    caption = caption || "Content of #{object_name}#{" for #{filter}" if filter}"

    gen_slickgrid(result, column_options, {
      caption:        caption,
      max_height:     max_height,
      show_pin_icon:  1
    })
  end

  # Switch between DBA_xxx and CDB_xxx for CDBs
  def dba_or_cdb(tablename)
    if PanoramaConnection.is_cdb?
      tablename.gsub(/^DBA/i, "CDB")
    else
      tablename
    end
  end

  # Key in ClientInfoStore for the list of revoked admin JWTs
  ADMIN_JWT_REVOCATION_STORE_KEY = 'panorama_admin_jwt_revocation'

  # Check the admin JWT from cookie: signature, expiration and not revoked by admin_logout
  # Tokens without jti (issued before revocation was possible) are not accepted
  def admin_jwt_valid?
    payload = decoded_admin_jwt_payload
    return false if payload.nil? || payload['jti'].nil?
    !admin_jwt_revoked?(payload['jti'])
  end

  # Revoke the admin JWT from cookie server side, so it can't be used anymore even if it was copied from the cookie
  # @return [void]
  def revoke_admin_jwt
    payload = decoded_admin_jwt_payload
    return if payload.nil? || payload['jti'].nil?                               # Invalid or expired tokens don't need to be revoked
    ClientInfoStore.update_for_client_key(ADMIN_JWT_REVOCATION_STORE_KEY, :revoked_jtis, default: {}) do |revoked_jtis|
      revoked_jtis = {} if revoked_jtis.class != Hash
      now = Time.now.to_i
      revoked_jtis.delete_if { |_jti, exp| exp.to_i < now }                     # Expired tokens are rejected anyway, no need to remember them
      revoked_jtis[payload['jti']] = payload['exp'].to_i
      revoked_jtis
    end
  end

  # Check for valid JWT and redirect to logon page if not valid
  # @return [TrueClass, FalseClass] true if redirect to login page forced, false if JWT is valid
  def force_login_if_admin_jwt_not_valid
    unless admin_jwt_valid?
      Rails.logger.info('ApplicationHelper.force_login_if_admin_jwt_not_valid') { "Unauthorized request without or with invalid token" }
      redirect_to url_for(controller: :admin,
                          action:     :show_admin_logon,
                          :params     => {origin_controller: controller_name, origin_action: action_name, browser_tab_id: @browser_tab_id },
                          :method     => :post
                  )
      true
    else
      false
    end
  end

  ####################################### only protected and private methods from here #####################################
  protected

  # @return [Hash, nil] the payload of the valid admin JWT from cookie or nil if no valid token
  def decoded_admin_jwt_payload
    token = cookies[:master]
    return nil if token.nil? || token == ''
    JWT.decode(token, jwt_secret, true, { algorithm: 'HS256' })[0]
  rescue JWT::DecodeError
    nil
  end

  # @param jti [String] the unique id of the JWT
  # @return [TrueClass, FalseClass] true if the token was revoked by admin_logout
  def admin_jwt_revoked?(jti)
    revoked_jtis = ClientInfoStore.read_for_client_key(ADMIN_JWT_REVOCATION_STORE_KEY, :revoked_jtis, default: {})
    revoked_jtis.class == Hash && revoked_jtis.key?(jti)
  end

  # @return [String] the secret used for signing the admin JWT, bound to the client by the client salt
  def jwt_secret
    Encryption.jwt_key(cookies[:client_salt])
  end

  def get_sga_sql_statement(instance, sql_id)  # Ermittlung formatierter SQL-Text

    def get_sga_sql_statement_internal(instance, sql_id)
      statement = sql_select_one(["\
        SELECT /* Panorama-Tool Ramm */ SQL_FullText
        FROM   GV$SQLArea
        WHERE  SQL_ID  = ?
        AND    Inst_ID = ?
        ",
                                  sql_id, instance, sql_id, instance
                                 ])
      statement
    end

    raise 'Parameter instance should not be nil' unless instance
    raise 'Parameter sql_id should not be nil' unless sql_id

    sql_statement = get_sga_sql_statement_internal(instance, sql_id)
    if sql_statement == '' # Nichts gefunden
      instances = sql_select_all 'SELECT Inst_ID FROM GV$Instance'
      instances.each do |i|
        if sql_statement == '' # Auf anderer Instance suchen, solange nicht gefunden
          sql_statement = get_sga_sql_statement_internal(i.inst_id, sql_id)
          sql_statement = "[Instance=#{i.inst_id}] #{sql_statement}" unless sql_statement == '' # abweichende Instance mit in Text aufnehmen
        end
      end
    end
    sql_statement
  end


  ######################################## only private methods from here ######################################
  private
  # Ermitteln Kurztext per DB aus SQL-ID
  def get_sql_shorttext_by_sql_id(sql_id)
    # erster Versuch direkt aus SGA zu lesen
    sql_text = sql_select_first_row ["\
                 SELECT /*+ Panorama-Tool Ramm */ SUBSTR(SQL_FullText, 1, 150) SQL_Text
                 FROM   gv$SQLArea
                 WHERE  SQL_ID = ?",
                           sql_id]

    if sql_text.nil? && !PackLicense.none_licensed? # Wenn nicht gefunden, dann in AWR-History suchen, but only if access is allowed
      sql_text = sql_select_first_row ["\
                   SELECT /*+ Panorama-Tool Ramm */ SUBSTR(SQL_Text, 1, 150) SQL_Text
                   FROM   DBA_Hist_SQLText
                   WHERE  DBID   = ?
                   AND    SQL_ID = ?",
                             get_dbid, sql_id]
    end

    if sql_text.nil?
      "< No SQL-text found for SQL-ID='#{sql_id}' >"
    else
      sql_text.sql_text
    end
  end # get_sql_shorttext_by_sql_id

  # Ausliefern des client-Keys
  # Options for all cookies set by Panorama
  # The cookies are marked as secure if the request came by HTTPS (also via reverse proxy with X-Forwarded-Proto),
  # so the browser never sends them unencrypted by HTTP later. Over plain HTTP the cookies remain usable.
  # Without a request (e.g. in tests calling initialize_client_key_cookie directly) secure is not set.
  # @param options [Hash] cookie options like value and expires
  # @return [Hash] the options extended by httponly and secure
  def secure_cookie_options(options)
    options = options.merge(httponly: true)
    options[:secure] = request.ssl? if defined?(request) && !request.nil?
    options
  end

  def get_decrypted_client_key
    if !defined?(@buffered_client_key) || @buffered_client_key.nil?
      return nil if cookies[:client_key].nil? && cookies[:client_salt].nil?  # Connect vom Job oder monitor
      @buffered_client_key = Encryption.decrypt_value(cookies[:client_key], cookies[:client_salt])      # raises InvalidMessage or InvalidSignature if not decryptable
    end
    @buffered_client_key
  rescue ActiveSupport::MessageEncryptor::InvalidMessage, ActiveSupport::MessageVerifier::InvalidSignature => e
    Rails.logger.error('ApplicationHelper.get_decrypted_client_key') { "#{e.class} '#{e.message}' raised while decrypting cookies[:client_key]" } # Don't log the cookie value
    #ExceptionHelper.log_exception_backtrace(e, 20)
    if cookies[:client_key].nil?
      raise("Your browser does not allow cookies for this URL!\nPlease enable usage of browser cookies for this URL and reload the page.")
    else
      cookies.delete(:client_key)                                               # Verwerfen des nicht entschlüsselbaren Cookies
      cookies.delete(:client_salt)
      ExceptionHelper.reraise_extended_exception(e, "while decrypting your client key from browser cookie. \nPlease try again.", log_location: 'ApplicationHelper.get_decrypted_client_key')
    end
  end

  # Get client specific value from ClientInfoStore
  def get_client_default(key, default_value)
    ClientInfoStore.read_for_client_key(get_decrypted_client_key,key, default: default_value)
  end

  # Set client specific value in ClientInfoStore
  def set_client_default(key, value)
    ClientInfoStore.write_for_client_key(get_decrypted_client_key,key, value)
  end

  # Ermitteln der Min- und Max-Abgrenzungen auf Basis Snap_ID für Zeitraum über alle Instanzen hinweg
  def get_min_max_snap_ids(time_selection_start, time_selection_end, dbid, raise_if_not_found: false)
    min_snap_id = sql_select_one ["SELECT /*+ Panorama-Tool Ramm */ MIN(Snap_ID)
                                    FROM   (SELECT MAX(Snap_ID) Snap_ID
                                            FROM   DBA_Hist_Snapshot
                                            WHERE DBID = ?
                                            AND Begin_Interval_Time <= TO_DATE(?, '#{sql_datetime_mask(time_selection_start)}')
                                            GROUP BY Instance_Number
                                           )
                                   ", dbid, time_selection_start
                                  ]
    unless min_snap_id   # Start vor Beginn der Aufzeichnungen, dann kleinste existierende Snap-ID
      min_snap_id = sql_select_one ['SELECT /*+ Panorama-Tool Ramm */ MIN(Snap_ID)
                                      FROM   DBA_Hist_Snapshot
                                      WHERE DBID = ?
                                     ', dbid
                                    ]
    end

    max_snap_id = sql_select_one ["SELECT /*+ Panorama-Tool Ramm */ MAX(Snap_ID)
                                    FROM   (SELECT MIN(Snap_ID) Snap_ID
                                            FROM   DBA_Hist_Snapshot
                                            WHERE DBID = ?
                                            AND End_Interval_Time + #{client_tz_offset_days} >= TO_DATE(?, '#{sql_datetime_mask(time_selection_end)}')
                                            GROUP BY Instance_Number
                                          )
                                   ", dbid, time_selection_end
                                  ]
    unless max_snap_id       # Letzten bekannten Snapshot werten, wenn End-Zeitpunkt in der Zukunft liegt
      max_snap_id = sql_select_one ['SELECT /*+ Panorama-Tool Ramm */ MAX(Snap_ID)
                                      FROM   DBA_Hist_Snapshot
                                      WHERE DBID = ?
                                     ', dbid
                                    ]
    end
    Rails.logger.debug "No snapshot found in #{PanoramaConnection.adjust_table_name('DBA_Hist_Snapshot')} for DBID=#{dbid}!" if min_snap_id.nil?
    Rails.logger.debug "No snapshot found in #{PanoramaConnection.adjust_table_name('DBA_Hist_Snapshot')} for DBID=#{dbid}!" if max_snap_id.nil?
    if raise_if_not_found && (min_snap_id.nil? || max_snap_id.nil?)
      raise "No AWR snapshot found for DBID=#{dbid} in table #{PanoramaConnection.adjust_table_name('DBA_Hist_Snapshot')}\nMin. Snap_ID = #{min_snap_id}, max. Snap_ID = #{max_snap_id}"
    end
    return min_snap_id, max_snap_id
  end

  # explain seconds to minutes, hours and days
  def seconds_explain(seconds, suppress_first_lf = false)
    return nil if seconds.nil?
    return nil if seconds == ''
    seconds = seconds.to_f
    return nil if seconds == 0
    retval = "#{"\n" unless suppress_first_lf}#{fn(seconds,2)} #{t(:seconds, default: 'seconds')}"
    retval << "\n= #{fn(seconds*1000000,1)} #{t(:microseconds, default: 'microseconds')}" if seconds < 0.01
    retval << "\n= #{fn(seconds*1000,1)} #{t(:milliseconds, default: 'milliseconds')}"    if seconds < 10
    retval << "\n= #{fn(seconds/60,1)} #{t(:minutes, default: 'minutes')}"                if seconds > 60
    retval << "\n= #{fn(seconds/3600,1)} #{t(:hours, default: 'hours')}"                  if seconds > 3600
    retval << "\n= #{fn(seconds/86400,1)} #{t(:days, default: 'days')}"                   if seconds > 86400
    retval
  end

  def size_explain(mbytes)
    return nil if mbytes.nil? || mbytes == ''
    fmbytes = mbytes.to_f
    return nil if fmbytes == 0
    retval = String.new
    retval << "\n= #{fn(fmbytes * 1024 * 1024)} Bytes"      if fmbytes < 0.01 && fmbytes > -0.01
    retval << "\n= #{fn(fmbytes * 1024, 1)    } Kilobytes"  if (fmbytes < 10     && fmbytes > 0.0001) || (fmbytes > -10 && fmbytes < -0.0001)
    retval << "\n= #{fn(fmbytes, 1 )          } Megabytes"  if (fmbytes < 10000  && fmbytes > 0.1) || (fmbytes > -10000 && fmbytes < -0.1)
    retval << "\n= #{fn(fmbytes / 1024, 1 ) } Gigabytes"  if fmbytes > 1000 || fmbytes < 1000000
    retval << "\n= #{fn(fmbytes / (1024 * 1024), 1 ) } Terabytes"  if fmbytes > 1000000
    retval
  end

  # Round a timestamp to the nearest full minute according to AWR snapshot cycle
  # @param [String] col_name Name of the DATE or TIMESTAMP column to round
  # @return [String] SQL snippet for rounding the timestamp column
  def awr_snapshot_ts_round(col_name)
    interval = PanoramaConnection.min_awr_interval
    "TRUNC(#{col_name}, 'HH') + ROUND( ( EXTRACT(MINUTE FROM CAST(#{col_name} AS TIMESTAMP)) + EXTRACT(SECOND FROM CAST(#{col_name} AS TIMESTAMP))/60 ) / #{interval} ) * INTERVAL '#{interval}' MINUTE"
  end
end
