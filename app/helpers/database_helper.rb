# encoding: utf-8

require 'encryption'

# Hilfsmethoden mit Bezug auf die aktuell verbundene Datenbank sowie verbundene Einstellunen wie Sprache
module DatabaseHelper

  # Generate the database expression to convert interval to the number of seconds
  # @param [String] column_expression the column expression to be converted
  # @return [String] the database expression to convert interval to the number of seconds
  def self.extract_seconds_from_interval(column_expression)
    "EXTRACT(DAY FROM #{column_expression})*86400 + EXTRACT(HOUR FROM #{column_expression})*3600 + EXTRACT(MINUTE FROM #{column_expression})*60 + EXTRACT(SECOND FROM #{column_expression})"
  end

  # Format für JQuery-UI Plugin DateTimePicker
  def timepicker_dateformat
    case get_locale
      when "de" then "dd.mm.yy"
      when "en" then "yy-mm-dd"
      else "dd.mm.yy"
    end
  end

  # Maske für Date/Time-Konvertierung per strftime bis auf Tag
  def strftime_format_with_days
    case get_locale
      when "de" then "%d.%m.%Y"
      when "en" then "%Y\u2011%m\u2011%d".encode('utf-8')                       # use unbreakable hyphen instead of '-'
      else "%d.%m.%Y"
    end
  end

  # Maske für Date/Time-Konvertierung per strftime bis auf sekunden
  def strftime_format_with_seconds
    case get_locale
      when "de" then "%d.%m.%Y %H:%M:%S"
      when "en" then "%Y\u2011%m\u2011%d %H:%M:%S".encode('utf-8')              # use unbreakable hyphen instead of '-'
      else "%d.%m.%Y %H:%M:%S"
    end
  end

  # Maske für Date/Time-Konvertierung per strftime bis auf sekunden-bruchteile
def strftime_format_with_fractions3
  case get_locale
  when "de" then "%d.%m.%Y %H:%M:%S.%3N"
  when "en" then "%Y\u2011%m\u2011%d %H:%M:%S.%3N".encode('utf-8')            # use unbreakable hyphen instead of '-'
  else "%d.%m.%Y %H:%M:%S.%3N"
  end
end

  # Maske für Date/Time-Konvertierung per strftime bis auf sekunden-bruchteile
  def strftime_format_with_fractions6
    case get_locale
    when "de" then "%d.%m.%Y %H:%M:%S.%6N"
    when "en" then "%Y\u2011%m\u2011%d %H:%M:%S.&ZeroWidthSpace;%6N".encode('utf-8')            # use unbreakable hyphen instead of '-'
    else "%d.%m.%Y %H:%M:%S.%6N"
    end
  end

  # Maske für Date/Time-Konvertierung per strftime bis auf Minuten
  def strftime_format_with_minutes
    case get_locale
      when "de" then "%d.%m.%Y %H:%M"
      when "en" then "%Y\u2011%m\u2011%d %H:%M".encode('utf-8')                 # use unbreakable hyphen instead of '-'
      else "%d.%m.%Y %H:%M"     # Deutsche Variante als default
    end
  end

  # Ersetzung in TO_CHAR / TO_DATE in SQL
  def sql_datetime_second_mask
    case get_locale
      when "de" then "DD.MM.YYYY HH24:MI:SS"
      when "en" then "YYYY-MM-DD HH24:MI:SS"
      else "DD.MM.YYYY HH24:MI:SS" # Deutsche Variante als default
    end
  end

  # Ersetzung in TO_CHAR / TO_DATE in SQL
  def sql_datetime_minute_mask
    case get_locale
      when "de" then "DD.MM.YYYY HH24:MI"
      when "en" then "YYYY-MM-DD HH24:MI"
      else "DD.MM.YYYY HH24:MI" # Deutsche Variante als default
    end
  end

    # Ersetzung in TO_CHAR / TO_DATE in SQL
  def sql_datetime_date_mask
    case get_locale
      when "de" then "DD.MM.YYYY"
      when "en" then "YYYY-MM-DD"
      else "DD.MM.YYYY" # Deutsche Variante als default
    end
  end

  # Entscheiden auf Grund der Länge der Eingabe, welche Maske hier zu verwenden ist
  def sql_datetime_mask(datetime_string)
    return "sql_datetime_mask: Parameter=nil" if datetime_string.nil?           # Maske nicht verwendbar
    datetime_string.strip!                                                      # remove leading and trailing blanks
    case datetime_string.length
      when 10 then sql_datetime_date_mask
      when 16 then sql_datetime_minute_mask
      when 19 then sql_datetime_second_mask
      else
        raise "sql_datetime_mask: No SQL datetime mask found for '#{datetime_string}'"
    end

  end

  # Menschenlesbare Ausgabe in Hints etc
  def human_datetime_minute_mask
    case get_locale
      when "de" then "TT.MM.JJJJ HH:MI"
      when "en" then "YYYY-MM-DD HH:MI"
      else "TT.MM.JJJJ HH:MI" # Deutsche Variante als default
    end
  end

  # Menschenlesbare Ausgabe in Hints etc
  def human_datetime_day_mask
    case get_locale
      when "de" then "TT.MM.JJJJ"
      when "en" then "YYYY-MM-DD"
      else "TT.MM.JJJJ" # Deutsche Variante als default
    end
  end


  def numeric_thousands_separator
    case get_locale
      when "de" then "."
      when "en" then ","
      else "." # Deutsche Variante als default
    end
  end


  def numeric_decimal_separator
    case get_locale
      when "de" then ","
      when "en" then "."
      else "," # Deutsche Variante als default
    end
  end

  # Format a single line SQL text for better readability, see SqlFormatter
  # @param [String] sql_text SQL statement
  # @param [String|Integer] window_width Width of the browser window in pixel
  def format_sql(sql_text, window_width)
    SqlFormatter.format(sql_text, window_width)
  end

  def system_userid_subselect
    if get_db_version >= '12.1'
      "SELECT /*+ NO_MERGE */ User_ID FROM All_Users WHERE Oracle_Maintained = 'Y'"
    else
      "SELECT /*+ NO_MERGE */ User_ID FROM All_Users WHERE UserName IN ('AFARIA', 'APPQOSSYS', 'AUDSYS', 'CTXSYS', 'DMSYS', 'DBMSXSTATS', 'DBSNMP', 'EXFSYS', 'FLAGENT',
'MDSYS', 'OLAPSYS', 'ORDSYS', 'OUTLN', 'PATCH', 'PERFSTAT',
'SYS', 'SYSBACKUP', 'SYSDG', 'SYSKM', 'SYSMAN', 'SYSTEM', 'TSMSYS', 'WMSYS', 'XDB') "
    end

  end

  def system_schema_subselect
    if get_db_version >= '12.1'
      "SELECT /*+ NO_MERGE */ UserName FROM All_Users WHERE Oracle_Maintained = 'Y'"
    else
      " 'AFARIA', 'APPQOSSYS', 'AUDSYS', 'CTXSYS', 'DMSYS', 'DBMSXSTATS', 'DBSNMP', 'EXFSYS', 'FLAGENT',
'MDSYS', 'OLAPSYS', 'ORDSYS', 'OUTLN', 'PATCH', 'PERFSTAT',
'SYS', 'SYSBACKUP', 'SYSDG', 'SYSKM', 'SYSMAN', 'SYSTEM', 'TSMSYS', 'WMSYS', 'XDB' "
    end
  end

end