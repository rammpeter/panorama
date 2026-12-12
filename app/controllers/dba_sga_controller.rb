# encoding: utf-8

require 'java'
class DbaSgaController < ApplicationController

  #require "dba_helper"   # Erweiterung der Controller um Helper-Methoden
  include DbaSgaHelper
  include DbaHelper
  include ExplainPlanHelper

  # Auflösung/Detaillierung der im Feld MODUL geührten Innformation
  def show_application_info
    info =explain_application_info(params[:org_text])
    if info[:short_info]
      explain_text = "#{info[:short_info]}<BR>#{info[:long_info]}"
    else
      explain_text = "nothing known for #{params[:org_text]}"        # Default
    end

    respond_to do |format|
      format.html {render :html => explain_text  }
    end
  end

  def show_sql_area_sql_id
    @filter = prepare_param :filter
    render_partial
  end

  def list_sql_area_sql_id  # Auswertung GV$SQLArea
    @modus = "GV$SQLArea"
    list_sql_area(@modus)
  end

  def list_sql_area_sql_id_childno # Auswertung GV$SQL
    @modus = "GV$SQL"
    list_sql_area(@modus)
  end

  def list_last_sql_from_sql_worksheet
    params[:maxResultCount] = 100
    params[:topSort] = 'LastActive'
    # params[:filter]  = params[:sql_statement]&.strip&.gsub(/;$/, '')
    params[:sql_id] = ClientInfoStore.read_for_client_key(get_decrypted_client_key,:last_used_worksheet_sql_id, default: '')
    show_popup_message("No previous SQL ID . Please execute a SQL statement in SQL Worksheet first.") if params[:sql_id] == ''
    params[:username] = sql_select_one "SELECT USER FROM DUAL"

    list_sql_area_sql_id                                                        # route to action
  end


  private
  def list_sql_area(modus)
    instance = prepare_param_instance

    @filters = {}
    @filters[:instance]     = instance              if instance
    @filters[:username]     = params[:username]     if prepare_param(:username)
    @filters[:sql_id]       = params[:sql_id]       if prepare_param(:sql_id)
    @filters[:filter]       = params[:filter]       if prepare_param(:filter)
    @filters[:sql_profile]  = params[:sql_profile]  if prepare_param(:sql_profile)
    @filters[:no_plsql]     = true                  unless prepare_param(:include_plsql)

    @sqls = fill_sql_area_list(modus, @filters,
                          params[:maxResultCount],
                          params[:topSort]
    )

    render_partial :list_sql_area
  end

  def fill_sql_area_list(modus, filters, max_result_count, top_sort) # Wird angesprungen aus Vor-Methode
    max_result_count = 100 unless max_result_count
    top_sort         = 'ElapsedTimeTotal' unless top_sort

    where_string = String.new
    where_values = []

    if filters[:instance]
      where_string << " AND s.Inst_ID = ?"
      where_values << filters[:instance]
    end

    if filters[:username]
      where_string << " AND u.UserName = UPPER(?)"
      where_values << filters[:username]
    end

    if filters[:filter]
      where_string << " AND UPPER(SQL_FullText) LIKE UPPER('%'||?||'%')"
      where_values << filters[:filter]
    end
    if filters[:sql_id]
      where_string << " AND s.SQL_ID LIKE '%'||?||'%'"
      where_values << filters[:sql_id]
    end

    if filters[:sql_profile]
      where_string << " AND s.SQL_Profile = ?"
      where_values << filters[:sql_profile]
    end

    if filters[:no_plsql]
      where_string << " AND s.Command_Type != 47" # PL/SQL EXECUTE
    end

    where_values << max_result_count

    sql_select_all ["\
      WITH Plans AS (SELECT /*+ NO_MERGE MATERIALIZE */ Inst_ID, SQL_ID, COUNT(*) Child_Count, MIN(Child_Number) Child_Number, MIN(RAWTOHEX(Child_Address)) Child_Address,
                            COUNT(DISTINCT Plan_Hash_Value) Plans
                     FROM   GV$SQL GROUP BY Inst_ID, SQL_ID
                    )
      SELECT /* Panorama-Tool Ramm */ *
      FROM (SELECT  SUBSTR(LTRIM(SQL_TEXT),1,40) SQL_Text,
                    s.SQL_Text Full_SQL_Text,
                    s.Inst_ID, #{"s.Con_ID, " if get_current_database[:cdb]} s.Parsing_Schema_Name,
                    u.USERNAME,
                    s.ELAPSED_TIME/1000000 ELAPSED_TIME_SECS,
                    (s.ELAPSED_TIME / 1000000) / DECODE(s.EXECUTIONS, 0, 1, s.EXECUTIONS) ELAPSED_TIME_SECS_PER_EXECUTE,
                    s.DISK_READS,
                    s.DISK_READS / DECODE(s.EXECUTIONS, 0, 1, s.EXECUTIONS) DISK_READS_PER_EXECUTE,
                    s.BUFFER_GETS,
                    (s.BUFFER_GETS / DECODE(s.EXECUTIONS, 0, 1, s.EXECUTIONS)) BUFFER_GETS_PER_EXEC,
                    s.EXECUTIONS,
                    s.PARSE_CALLS, s.SORTS, s.LOADS,
                    s.ROWS_PROCESSED,
                    s.Rows_Processed / DECODE(s.EXECUTIONS, 0, 1, s.EXECUTIONS) Rows_Processed_PER_EXECUTE,
                    CASE WHEN s.Buffer_Gets > 0 AND s.Disk_Reads < s.Buffer_Gets THEN
                    100 * (s.Buffer_Gets - s.Disk_Reads) / GREATEST(s.Buffer_Gets, 1) END Hit_Ratio,
                    TO_DATE(s.First_Load_Time, 'YYYY-MM-DD/HH24:MI:SS') First_Load_Time,
                    s.SHARABLE_MEM, s.PERSISTENT_MEM, s.RUNTIME_MEM,
                    ROUND(s.CPU_TIME / 1000000, 3) CPU_TIME_SECS,
                    ROUND(s.Cluster_Wait_Time / 1000000, 3) Cluster_Wait_Time_SECS,
                    ROUND((s.CPU_TIME / 1000000) / DECODE(s.EXECUTIONS, 0, 1, s.EXECUTIONS), 3) AS CPU_TIME_SECS_PER_EXECUTE,
                    s.SQL_ID, s.Plan_Hash_Value, s.Object_Status, s.Last_Active_Time,
                    c.Child_Count, c.Plans
                    #{modus=="GV$SQL" ? ", s.Child_Number, RAWTOHEX(s.Child_Address) Child_Address" : ", c.Child_Number, c.Child_Address, s.Version_Count" }
            FROM   #{modus} s
            LEFT OUTER JOIN DBA_USERS u ON u.User_ID = s.Parsing_User_ID
            LEFT OUTER JOIN Plans c ON c.Inst_ID=s.Inst_ID AND c.SQL_ID=s.SQL_ID
            WHERE 1 = 1 -- damit nachfolgende Klauseln mit AND beginnen können
                #{where_string}
                #{" AND Rows_Processed>0" if top_sort == 'BufferGetsPerRow'}
            ORDER BY #{sql_area_sort_criteria(modus)[top_sort.to_sym][:sql]}
           )
      WHERE ROWNUM <= ?
      ORDER BY #{sql_area_sort_criteria(modus)[top_sort.to_sym][:sql]}
      "
    ].concat(where_values)
  end

  private
  # Modus enthält GV$SQL oder GV$SQLArea
  def fill_sql_sga_stat(modus, instance, sql_id, object_status, child_number=nil, parsing_schema_name=nil, child_address=nil, con_id=nil)
    stats_join = if modus == 'GV$SQL'
                   "JOIN gv$SQLStats_Plan_Hash st ON st.Inst_ID = s.Inst_ID AND st.SQL_ID = s.SQL_ID AND st.Plan_Hash_Value = s.Plan_Hash_Value"
                 else
                   "JOIN gv$SQLStats st ON st.Inst_ID = s.Inst_ID AND st.SQL_ID = s.SQL_ID"
                 end

    where_string = String.new
    where_values = []

    if instance
      where_string << " AND s.Inst_ID = ?"
      where_values << instance
    end

    if object_status
      where_string << " AND s.Object_Status = ?"
      where_values << object_status
    end

    if modus == "GV$SQL"
      where_string << " AND s.Child_Number = ?"
      where_values << child_number

      unless child_address.nil?
        where_string << " AND s.Child_Address = HEXTORAW(?)"
        where_values << child_address
      end
    end

    if parsing_schema_name
      where_string << " AND s.Parsing_Schema_Name = ?"
      where_values << parsing_schema_name
    end

    if con_id
      where_string << " AND s.Con_ID = ?"
      where_values << con_id
    end

    sql = sql_select_first_row ["\
      SELECT /* Panorama-Tool Ramm */
                s.ELAPSED_TIME/1000000 ELAPSED_TIME_SECS,
                s.Inst_ID, s.Object_Status,
                s.DISK_READS,
                s.BUFFER_GETS,
                s.EXECUTIONS, s.Fetches,
                s.PARSE_CALLS, s.SORTS,
                s.Loads, s.Locked_Total, s.Pinned_Total,
                s.ROWS_PROCESSED, s.Invalidations,
                CASE WHEN s.Buffer_Gets > 0 AND s.Disk_Reads < s.Buffer_Gets THEN
                100 * (s.Buffer_Gets - s.Disk_Reads) / GREATEST(s.Buffer_Gets, 1) END Hit_Ratio,
                TO_DATE(s.First_Load_Time, 'YYYY-MM-DD/HH24:MI:SS') First_Load_Time,
                TO_DATE(s.Last_Load_Time, 'YYYY-MM-DD/HH24:MI:SS') Last_Load_Time,
                s.SHARABLE_MEM, s.PERSISTENT_MEM, s.RUNTIME_MEM,
                s.Last_Active_Time,
                s.CPU_TIME/1000000 CPU_TIME_SECS,
                s.Application_Wait_Time/1000000 Application_Wait_Time_secs,
                s.Concurrency_Wait_Time/1000000 Concurrency_Wait_Time_secs,
                s.Cluster_Wait_Time/1000000     Cluster_Wait_Time_secs,
                s.User_IO_Wait_Time/1000000     User_IO_Wait_Time_secs,
                s.PLSQL_Exec_Time/1000000       PLSQL_Exec_Time_secs,
                s.SQL_ID,
                #{modus=="GV$SQL" ? "Child_Number, RAWTOHEX(Child_Address) Child_Address, " : "" }
                s.Plan_Hash_Value, /* Enthaelt im Falle v$SQLArea nur einem von mehreren moeglichen Werten */
                s.Optimizer_Env_Hash_Value, s.Module, s.Action, s.Inst_ID,
                s.Parsing_Schema_Name, SQL_Profile,
                o.Owner Program_Owner, o.Object_Name Program_Name, o.Object_Type Program_Type, o.Last_DDL_Time Program_Last_DDL_Time,
                s.Program_Line# Program_LineNo, #{'SQL_Plan_Baseline, ' if get_db_version >= '11.2'}
                s.Exact_Matching_Signature /* DBMS_SQLTUNE.SQLTEXT_TO_SIGNATURE(SQL_FullText, 0) */ Exact_Signature,
                s.Force_Matching_Signature /* DBMS_SQLTUNE.SQLTEXT_TO_SIGNATURE(SQL_FullText, 1) */ Force_Signature,
                st.Avg_Hard_Parse_Time/1000 Avg_Hard_Parse_Time_ms
           FROM #{modus} s
           #{stats_join} /* alias st */
           LEFT OUTER JOIN DBA_Objects o ON o.Object_ID = s.Program_ID -- PL/SQL-Program
           WHERE s.SQL_ID  = ? #{where_string}
           ", sql_id].concat where_values
    if sql.nil? && object_status
      sql = fill_sql_sga_stat(modus, instance, sql_id, nil, child_number, parsing_schema_name)
      add_statusbar_message("No SQL found with Object_Status='#{object_status}' in #{modus}. Filter Object_Status is suppressed now.")
    end
    if sql.nil? && parsing_schema_name
      sql = fill_sql_sga_stat(modus, instance, sql_id, object_status, child_number, nil)
      add_statusbar_message("No SQL found with Parsing_Schema_Name='#{parsing_schema_name}' in #{modus}. Filter Parsing_Schema_Name is suppressed now.")
    end

    return nil if sql.nil?

    if modus == "GV$SQL"
      sql[:child_count] = 1                                                    # not from DB
      sql[:plan_hash_value_count] = 1                                          # not from DB
    else
      sql_counts = sql_select_first_row ["SELECT COUNT(*) child_count, COUNT(DISTINCT Plan_Hash_Value) Plan_Hash_Value_Count,
                                                 MIN(TO_DATE(c.Last_Load_Time, 'YYYY-MM-DD/HH24:MI:SS')) Min_Last_Load_Time
                                          FROM   GV$SQL c
                                          WHERE c.Inst_ID = ? AND c.SQL_ID = ?", @instance, @sql_id]
      #noinspection RubyResolve,RubyNilAnalysis
      sql[:child_count]            = sql_counts.child_count
      sql[:plan_hash_value_count]  = sql_counts.plan_hash_value_count
      sql[:min_last_load_time]     = sql_counts.min_last_load_time
    end

    sql
  end

  # get sums over various records in gv$SQL
  def v_sql_sums(instance, sql_id, object_status, parsing_schema_name, con_id)
    where_string = String.new
    where_values = []

    if instance
      where_string << " AND s.Inst_ID = ?"
      where_values << instance
    end

    if object_status
      where_string << " AND s.Object_Status = ?"
      where_values << object_status
    end

    if parsing_schema_name
      where_string << " AND s.Parsing_Schema_Name = ?"
      where_values << parsing_schema_name
    end

    if con_id
      where_string << " AND s.Con_ID = ?"
      where_values << con_id
    end

    sql_select_first_row ["\
      SELECT COUNT(*) Child_Count
      FROM   gv$SQL s
      WHERE  s.SQL_ID = ?
      #{where_string}
      ", sql_id].concat(where_values)
  end




    def get_open_cursor_count(instance, sql_id)
    sql_select_one ["\
        SELECT /* Panorama-Tool Ramm */ COUNT(*)
        FROM   gv$Open_Cursor o
        WHERE  o.Inst_ID = ?
        AND    o.SQL_ID  = ?",
        instance, sql_id]
  end

  def get_sql_bind_count(instance, sql_id, child_number = nil, child_address = nil)
    sql_select_one ["\
      SELECT COUNT(*)
      FROM   gv$SQL_Bind_Capture c
      WHERE  Inst_ID = ?
      AND    SQL_ID  = ?
      #{" AND Child_Number  = ?" unless child_number.nil?}
      #{" AND Child_Address = HEXTORAW(?)" unless child_address.nil?}
      ", instance, sql_id ]
                                .concat(child_number.nil?  ? [] : [child_number])
                                .concat(child_address.nil? ? [] : [child_address])
  end

  def get_execution_plan_count(instance, sql_id, child_number = nil, child_address = nil)
    result = sql_select_first_row ["\
      SELECT COUNT(DISTINCT Plan_Hash_Value) Plan_Hash_Values, COUNT(DISTINCT Object_Owner||'.'||Object_Name)-1 Objects
      FROM   gv$SQL_Plan
      WHERE  Inst_ID = ?
      AND    SQL_ID  = ?
      #{" AND Child_Number  = ?" unless child_number.nil?}
                    #{" AND Child_Address = HEXTORAW(?)" unless child_address.nil?}
      ", instance, sql_id ]
                       .concat(child_number.nil?  ? [] : [child_number])
                       .concat(child_address.nil? ? [] : [child_address])

    if result
      return result.plan_hash_values, result.objects
    else
      return nil, nil
    end
  end

  public

  def list_sql_profile_detail
    @profile_name = params[:profile_name]

    @details = sql_select_all ["\
                SELECT Comp_Data
                FROM   DBMSHSXP_SQL_PROFILE_ATTR
                WHERE  Profile_Name = ?", @profile_name]
    render_partial
  end

  # Erzeugt Daten für execution plan
  #def get_sga_execution_plan(modus, sql_id, instance, child_number, child_address, restrict_ash_to_child)
  def list_sql_detail_execution_plan
    @sql_id                 = prepare_param :sql_id
    @instance               = prepare_param_instance
    @child_number           = prepare_param_int :child_number
    @child_address          = prepare_param :child_address
    @show_adaptive_plans    = prepare_param_int :show_adaptive_plans

    where_string = String.new
    where_values = []

    if !@child_number.nil?
      where_string << ' AND Child_Number = ?'
      where_values << @child_number
    end

    if !@child_address.nil?
      where_string << ' AND Child_Address = HEXTORAW(?)'
      where_values << @child_address
    end

    @include_ash_in_sql = get_db_version >= "11.2" && (PackLicense.diagnostics_pack_licensed? || PackLicense.panorama_sampler_active?)

    @multiplans = sql_select_all ["\
      SELECT p.Plan_Hash_Value, p.Child_Count, p.Min_Child_Number, s.Executions, s.elapsed_secs_per_exec
      FROM   (SELECT Plan_Hash_Value, COUNT(DISTINCT Child_Number) Child_Count, MIN(Child_Number) Min_Child_Number
              FROM   gv$SQL_Plan
              WHERE  SQL_ID  = ?
              AND    Inst_ID = ?
              #{where_string}
              GROUP BY Plan_Hash_Value
             ) p
      JOIN   (SELECT Plan_Hash_Value, SUM(Executions) Executions,
                     CASE WHEN SUM(Executions) = 0 THEN 0 ELSE SUM(Elapsed_Time)/1000000 / SUM(Executions) END elapsed_secs_per_exec
              FROM   gv$SQL
              WHERE  SQL_ID  = ?
              AND    Inst_ID = ?
              #{where_string}
              GROUP BY Plan_Hash_Value
             ) s ON s.Plan_Hash_Value = p.Plan_Hash_Value
      ", @sql_id, @instance].concat(where_values).concat([@sql_id, @instance]).concat(where_values)

    if get_db_version >= '12.1'
      display_map_records = sql_select_all ["\
        SELECT plan_hash_Value, X.*
        FROM gv$sql_plan,
        XMLTABLE ( '/other_xml/display_map/row' passing XMLTYPE(other_xml ) COLUMNS
          op  NUMBER PATH '@op',    -- operation
          dis NUMBER PATH '@dis',   -- display
          par NUMBER PATH '@par',   -- parent
          prt NUMBER PATH '@prt',   -- unknown
          dep NUMBER PATH '@dep',   -- depth
          skp NUMBER PATH '@skp'    -- skip
        ) (+) AS X
        WHERE  SQL_ID = ?
        AND    Inst_ID = ?
        #{where_string}
        AND other_xml   IS NOT NULL
        ", @sql_id, @instance].concat(where_values)
    else
      display_map_records = []
    end

    all_plans = sql_select_all ["\
        SELECT /* Panorama-Tool Ramm */
          p.Operation, p.Options, p.Object_Owner, p.Object_Name, p.Object_Type, p.Object_Alias, p.QBlock_Name, p.Timestamp, p.Optimizer, p.Plan_Hash_Value,
          p.Other_Tag, p.Other_XML, p.Other, Version_Orange_Count, Version_Red_Count, Child_Number,
          Depth, Access_Predicates, Filter_Predicates, Projection, p.temp_Space/(1024*1024) Temp_Space_MB, Distribution,
          ID, Parent_ID, p.Search_Columns,
          Last_Starts, Starts, Last_Output_Rows, Output_Rows,
          Last_CR_Buffer_Gets, CR_Buffer_Gets,
          Last_CU_Buffer_Gets, CU_Buffer_Gets,
          Last_Disk_Reads, Disk_Reads,
          Last_Disk_Writes, Disk_Writes,
          Last_Elapsed_Time/1000 Last_Elapsed_Time, Elapsed_Time/1000 Elapsed_Time,
          p.Cost, p.Cardinality, p.CPU_Cost, p.IO_Cost, p.Bytes, p.Partition_Start, p.Partition_Stop, p.Partition_ID, p.Time,
          p.Policy, p.Estimated_Optimal_Size, p.Estimated_Onepass_Size, p.Last_Memory_Used, p.Last_Execution, p.Last_Degree,
          p.Total_Executions, p.Optimal_Executions, p.Onepass_Executions, p.Multipasses_Executions, p.Active_Time,
          p.Max_TempSeg_Size, p.Last_Tempseg_Size,
          NVL(t.Num_Rows, i.Num_Rows) Num_Rows,
          NVL(t.Last_Analyzed, i.Last_Analyzed) Last_Analyzed,
          o.Created, o.Last_DDL_Time, TO_DATE(o.Timestamp, 'YYYY-MM-DD:HH24:MI:SS') Last_Spec_TS,
          (SELECT SUM(Bytes)/(1024*1024) FROM DBA_Segments s WHERE s.Owner=p.Object_Owner AND s.Segment_Name=p.Object_Name) MBytes
          #{", a.DB_Time_Seconds, a.CPU_Seconds, a.Waiting_Seconds, a.Read_IO_Requests, a.Write_IO_Requests,
               a.IO_Requests, a.Read_IO_Bytes, a.Write_IO_Bytes, a.Interconnect_IO_Bytes, a.Min_Sample_Time, a.Max_Sample_Time, a.Max_Temp_ASH_MB, a.Max_PGA_ASH_MB, a.Max_PQ_Sessions " if @include_ash_in_sql}
        FROM   (SELECT /*+ NO_MERGE */ p.*,
                       Count(*) OVER (PARTITION BY p.Parent_ID, p.Operation, p.Options, p.Object_Owner,    -- p.ID nicht abgleichen, damit Verschiebungen im Plan toleriert werden
                                     CASE WHEN p.Object_Name LIKE ':TQ%'
                                       THEN 'Hugo'
                                       ELSE p.Object_Name END,
                                     p.Other_Tag, p.Depth,
                                     p.Access_Predicates, p.Filter_Predicates, p.Distribution
                       ) Version_Orange_Count,
                         Count(*) OVER (PARTITION BY p.Parent_ID, p.Operation, p.Options, p.Object_Owner,     -- p.ID nicht abgleichen, damit Verschiebungen im Plan toleriert werden
                                     CASE WHEN p.Object_Name LIKE ':TQ%'
                                       THEN 'Hugo'
                                       ELSE p.Object_Name END,
                                    p.Depth
                       ) Version_Red_Count
                FROM   gV$SQL_Plan_Statistics_All p
                WHERE  p.Inst_ID         = ?
                AND    p.SQL_ID          = ?
                #{where_string}
               ) p
        LEFT OUTER JOIN DBA_All_Tables t ON t.Owner=p.Object_Owner AND t.Table_Name=p.Object_Name
        LEFT OUTER JOIN DBA_Indexes i ON i.Owner=p.Object_Owner AND i.Index_Name=p.Object_Name
        #{" LEFT OUTER JOIN (SELECT SQL_PLan_Line_ID, SQL_Plan_Hash_Value,
                                    SUM(DB_Time_Seconds)                    DB_Time_Seconds,
                                    SUM(CPU_Seconds)                        CPU_Seconds,
                                    SUM(Waiting_Seconds)                    Waiting_Seconds,
                                    SUM(Read_IO_Requests)                   Read_IO_Requests,
                                    SUM(Write_IO_Requests)                  Write_IO_Requests,
                                    SUM(IO_Requests)                        IO_Requests,
                                    SUM(Read_IO_Bytes)                      Read_IO_Bytes,
                                    SUM(Write_IO_Bytes)                     Write_IO_Bytes,
                                    SUM(Interconnect_IO_Bytes)              Interconnect_IO_Bytes,
                                    MIN(Min_Sample_Time)                    Min_Sample_Time,
                                    MAX(Max_Sample_Time)                    Max_Sample_Time,
                                    MAX(Temp)/(1024*1024)                   Max_Temp_ASH_MB,
                                    MAX(PGA)/(1024*1024)                    Max_PGA_ASH_MB,
                                    MAX(PQ_Sessions)                        Max_PQ_Sessions     -- max. Anzahl PQ-Slaves + Koordinator für eine konkrete Koordinator-Session
                             FROM   (
                                     SELECT SQL_PLan_Line_ID, SQL_Plan_Hash_Value,
                                            COUNT(*)                                                   DB_Time_Seconds,
                                            SUM(CASE WHEN Session_State = 'ON CPU'  THEN 1 ELSE 0 END) CPU_Seconds,
                                            SUM(CASE WHEN Session_State = 'WAITING' THEN 1 ELSE 0 END) Waiting_Seconds,
                                            SUM(Delta_Read_IO_Requests)       Read_IO_Requests,
                                            SUM(Delta_Write_IO_Requests)      Write_IO_Requests,
                                            SUM(NVL(Delta_Read_IO_Requests,0)+NVL(Delta_Write_IO_Requests,0)) IO_Requests,
                                            SUM(Delta_Read_IO_Bytes)          Read_IO_Bytes,
                                            SUM(Delta_Write_IO_Bytes)         Write_IO_Bytes,
                                            SUM(Delta_Interconnect_IO_Bytes)  Interconnect_IO_Bytes,
                                            MIN(Sample_Time)                  Min_Sample_Time,
                                            MAX(Sample_Time)                  Max_Sample_Time,
                                            SUM(Temp_Space_Allocated)         Temp,
                                            SUM(PGA_Allocated)                PGA,
                                            COUNT(DISTINCT CASE WHEN QC_Session_ID IS NULL OR QC_Session_ID = Session_ID THEN NULL ELSE Session_ID END) PQ_Sessions   -- Anzahl unterschiedliche PQ-Slaves + Koordinator für diese Koordiantor-Session
                                     FROM   gv$Active_Session_History
                                     WHERE  SQL_ID              = ?
                                     AND    Inst_ID             = ?
                                     #{"AND SQL_Child_Number = ?" if !@child_number.nil?}   -- auch andere Child-Cursoren von PQ beruecksichtigen wenn Child-uebergreifend angefragt
                                     GROUP BY SQL_Plan_Line_ID, SQL_Plan_Hash_Value, NVL(QC_Session_ID, Session_ID), Sample_ID   -- Alle PQ-Werte mit auf Session kumulieren
                                    )
                             GROUP BY SQL_Plan_Line_ID, SQL_Plan_Hash_Value
                 ) a ON a.SQL_Plan_Line_ID = p.ID AND a.SQL_Plan_Hash_Value = p.Plan_Hash_Value
          " if @include_ash_in_sql}
        -- Object_Type ensures that only one record is gotten from DBA_Objects even if object is partitioned
        -- Content after blank does not matter for object_type (like 'INDEX (UNIQUE)')
        LEFT OUTER JOIN DBA_Objects o ON o.Owner = p.Object_Owner AND o.Object_Name = p.Object_Name AND o.Object_Type = DECODE(INSTR(p.Object_Type, ' '), 0, p.Object_Type, SUBSTR(p.Object_Type, 1, INSTR(p.Object_Type, ' ')-1))
        ORDER BY ID
        ", @instance, @sql_id]
                                   .concat(where_values)
                                   .concat(@include_ash_in_sql ? [@sql_id, @instance].concat(!@child_number.nil? ? [@child_number] : []) : [])


    @multiplans.each do |mp|
      mp[:plans] = ajust_plan_records_for_adaptive(plan:                  mp,
                                                   plan_lines:            all_plans,
                                                   display_map_records:   display_map_records,
                                                   show_adaptive_plans:    @show_adaptive_plans
      )
      calculate_execution_order_in_plan(mp[:plans])                             # Calc. execution order by parent relationship
      calculate_values_per_plan_line(mp[:plans])                          # Strip the calculated time down to single plan line
      hint_usage_from_other_xml(mp[:plans])                                     # Extract hint usage from other_tag
    end

    @additional_ash_message = String.new
    if !@child_number.nil?
      child_count = sql_select_one ["SELECT COUNT(*) FROM gv$SQL WHERE Inst_ID = ? AND SQL_ID = ?", @instance, @sql_id]
      @additional_ash_message << "\nASH-values are for child_number=#{@child_number} only but #{child_count} children exists for this SQL-ID and Instance" if child_count > 1
    end

    # If no ASH records are found, then show a message
    if PackLicense.diagnostics_pack_licensed? && all_plans.reduce(0) { |total, elem| total + (elem.db_time_seconds||0) } == 0
      last_active_time = sql_select_one ["SELECT MAX(Last_Active_Time) Last_Active_Time FROM gv$SQL WHERE Inst_ID = ? AND SQL_ID = ? #{where_string}",  @instance, @sql_id].concat(where_values)
      min_ash_time = sql_select_one ["SELECT MIN(Sample_Time) Min_Sample_Time FROM gv$Active_Session_History WHERE Inst_ID = ?",  @instance]
      if last_active_time && (min_ash_time.nil? || last_active_time < min_ash_time)
        @additional_ash_message << "\nNo ASH records found before last active time of this SQL (#{localeDateTime(last_active_time)})."
        @additional_ash_message << "\nFirst ASH record is of #{localeDateTime(min_ash_time)}."
        @additional_ash_message << "\nPlease use historic AWR view (Button 'Full history') to evaluate the DB time at operation level."
      end
    end

    if @multiplans.count > 0
      render_partial :list_sql_detail_execution_plan
    else
      show_popup_message("No execution plan found for SQL ID = '#{@sql_id}'#{", instance = #{@instance}" if @instance}#{", child number = #{@child_number}" if @child_number}#{", child address = '#{@child_address}'" if @child_address}")
    end
  end

  def list_sql_detail_execution_plan_additional_info
    other_xml = prepare_param :other_xml
    @plan_additions = extract_additional_info_from_other_xml(other_xml)
    @caption_addition = " from #{PanoramaConnection.adjust_table_name('DBA_Hist_SQL_Plan')}.Other_XML"
    render_partial :list_sql_detail_execution_plan_additional_info, controller: :dba_sga
  end


  # Anzeige Einzeldetails des SQL
  def list_sql_detail_sql_id_or_history
    instance            = prepare_param_instance
    sql_id              = prepare_param(:sql_id)
    parsing_schema_name = prepare_param(:parsing_schema_name)
    con_id              = prepare_param(:con_id)

    where_string = String.new
    where_values = []

    if instance
      where_string << " AND Inst_ID = ?"
      where_values << instance
    end

    if parsing_schema_name
      where_string << " AND Parsing_Schema_Name = ?"
      where_values << parsing_schema_name
    end

    if con_id
      where_string << " AND Con_ID = ?"
      where_values << con_id
    end

    sql_count = sql_select_one ["SELECT COUNT(*) FROM gv$SQLArea WHERE SQL_ID = ? #{where_string}", sql_id].concat(where_values)
    if sql_count > 0
      add_statusbar_message("SQL found in SGA! Showing content from SGA instead of AWR history.")
      list_sql_detail_sql_id
    else
      params[:statusbar_message] = "SQL not found in SGA! Showing history from AWR."
      redirect_to url_for(controller: :dba_history, action: :list_sql_detail_historic, params: params.permit! , method: :post) # skip_brakeman_check for permit!
    end

  end

  def list_sql_detail_sql_id_childno
    @time_selection_start = prepare_param :time_selection_start                 # alternative time range if SQL is not in SGA
    @time_selection_end   = prepare_param :time_selection_end                   # alternative time range if SQL is not in SGA
    @modus = "GV$SQL"   # Detaillierung SQL-ID, ChildNo
    @dbid         = prepare_param_dbid
    @instance     = prepare_param_instance
    @sql_id       = params[:sql_id]
    @child_number = params[:child_number].to_i
    @child_address  = prepare_param :child_address
    @object_status= params[:object_status]
    @object_status='VALID' if @object_status.nil? || @object_status == ''  # wenn kein status als Parameter uebergeben, dann VALID voraussetzen
    @parsing_schema_name  = prepare_param :parsing_schema_name
    @con_id       = prepare_param :con_id


    @sql                  = fill_sql_sga_stat("GV$SQL", @instance, @sql_id, @object_status, @child_number, @parsing_schema_name, @child_address, @con_id)

    @v_sql_sums           = v_sql_sums(@instance, @sql_id, @object_status, @parsing_schema_name, @con_id)

    @sql_statement        = get_sga_sql_statement(@instance, @sql_id)
    @sql_bind_count       = get_sql_bind_count(@instance, @sql_id, @child_number, @child_address)
    @execution_plan_count, @plan_object_count = get_execution_plan_count(@instance, @sql_id, @child_number, @child_address)
    @open_cursors         = get_open_cursor_count(@instance, @sql_id)

    if @sql
      @sql_monitor_reports_count = get_sql_monitor_count(@dbid, @instance, @sql_id, localeDateTime(@sql.first_load_time, :minutes), localeDateTime(PanoramaConnection.db_current_time, :minutes))

      render_partial :list_sql_detail_sql_id_childno
    else
      if @time_selection_start && @time_selection_end
        redirect_to url_for(controller: :dba_history, action: :list_sql_detail_historic, params: params.permit!, method: :post) # skip_brakeman_check for permit!
      else
        # Use format html for popup message to ensure working in test
        show_popup_message("#{t(:dba_sga_list_sql_detail_sql_id_childno_no_hit_msg, :default=>'No record found in GV$SQL for')} SQL_ID='#{@sql_id}', Instance=#{@instance}, Child_Number=#{@child_number}")
      end
    end
  end

  # Details auf Ebene SQL_ID kumuliert über Child-Cursoren
  def list_sql_detail_sql_id
    @time_selection_start = prepare_param :time_selection_start                 # alternative time range if SQL is not in SGA
    @time_selection_end   = prepare_param :time_selection_end                   # alternative time range if SQL is not in SGA
    @dbid         = prepare_param_dbid
    @instance = prepare_param_instance
    @sql_id   = params[:sql_id].strip
    @object_status= params[:object_status]
    @object_status='VALID' if @object_status.nil? || @object_status == ''  # wenn kein status als Parameter uebergeben, dann VALID voraussetzen
    @parsing_schema_name  = prepare_param :parsing_schema_name
    @con_id  = prepare_param :con_id

    # Liste der Child-Cursoren
    @sqls = sql_select_all ["SELECT Inst_ID, Child_Number FROM gv$SQL WHERE SQL_ID = ?#{" AND Inst_ID = ?" if @instance}", @sql_id].concat(@instance ? [@instance]: [])

    if @sqls.count == 0
      if @time_selection_start && @time_selection_end
        redirect_to url_for(controller: :dba_history, action: :list_sql_detail_historic, params: params.permit!, method: :post)
        return
      else
        show_popup_message "SQL-ID '#{@sql_id}' not found in GV$SQL for instance = #{@instance} !"
        return
      end
    end


      # Test auf unterschiedliche Instances in Treffern,  Hash[@sqls.map{|s| [s.int_id, 1]}].count sollte dies auch tun
    instances = {}
    @sqls.each do |s|
      instances[s.inst_id] = 1
    end
    if instances.count > 1
      list_sql_area_sql_id                                                      # Auswahl der konkreten Instance aus Liste auslösen
      return
    end

    @instance = @sqls[0].inst_id                                                # ab hier kann es nur Records einer Instance geben

    if @sqls.count == 1     # Nur einen Child-Cursor gefunden, dann direkt weiterleiten an Anzeige auf Child-Ebene
      add_statusbar_message(t(:dba_sga_list_sql_detail_sql_id_only_one_child_msg, :default=>"Only one child record found in gv$SQL, therefore child level view directly chooen"))
      params[:instance]     = @instance
      params[:child_number] = @sqls[0].child_number
      list_sql_detail_sql_id_childno  # Anzeige der Child-Info
      return
    end

    @sql = fill_sql_sga_stat("GV$SQLArea", @instance, @sql_id, @object_status, nil, @parsing_schema_name, nil, @con_id)

    @sql_statement        = get_sga_sql_statement(@instance, params[:sql_id])
    @sql_bind_count       = get_sql_bind_count(@instance, @sql_id)
    @execution_plan_count, @plan_object_count = get_execution_plan_count(@instance, @sql_id)

    @open_cursors          = get_open_cursor_count(@instance, @sql_id)
    @sql_monitor_reports_count = get_sql_monitor_count(@dbid, @instance, @sql_id, localeDateTime(@sql.first_load_time, :minutes), localeDateTime(PanoramaConnection.db_current_time, :minutes))

    @sql_child_info = sql_select_first_row ["SELECT COUNT(DISTINCT plan_hash_value) Plan_Count,
                                                   MIN(Child_Number)          Min_Child_Number,
                                                   MIN(RAWTOHEX(Child_Address)) KEEP (DENSE_RANK FIRST ORDER BY Child_Number)   Min_Child_Address
                                            FROM   gv$SQL
                                            WHERE  Inst_ID = ? AND SQL_ID = ?", @instance, @sql_id]

    #@plans = get_sga_execution_plan('GV$SQLArea', @sql_id, @instance, sql_child_info.min_child_number, sql_child_info.min_child_address, false) if @sql_child_info.plan_count == 1 # Nur anzeigen wenn eindeutig immer der selbe plan

    if @sql_child_info.plan_count > 1
      add_statusbar_message("Multiple different execution plans exist for this SQL-ID!\nPlease select one SQL child number for exact execution plan of this child cursor.")
    end

    render_partial :list_sql_detail_sql_id
  end
  def list_pga_sql_workareas
    @sql_id       = prepare_param :sql_id
    @child_number = prepare_param_int :child_number
    @update_area  = prepare_param :update_area    # render subviews in the given area

    # PGA-Workarea-Nutzung
    @workareas = sql_select_all ["\
    SELECT /* Panorama Ramm */ w.*,
           s.Serial# Serial_No,
           s.SQL_Child_Number,
           s.Status,
           SYSDATE - s.Last_Call_ET/86400 Last_Call,
           sq.Serial# QCSerial_No
    FROM   gv$SQL_Workarea_Active w
    JOIN   gv$Session s ON s.Inst_ID=w.Inst_ID AND s.SID=w.SID
    LEFT OUTER JOIN gv$Session sq ON sq.Inst_ID=w.QCInst_ID AND sq.SID=w.QCSID
    /* s.SQL_Child_Number is valid / not null only during execution of the SQL. The workarea may remain until close of cursor. */
    WHERE  w.SQL_ID = ?#{" AND (s.SQL_Child_Number IS NULL OR s.SQL_Child_Number = ?)" if @child_number}
    ORDER BY w.QCSID, w.SID
    ",  @sql_id].concat(@child_number.nil? ? [] : [@child_number])

    render_partial :list_pga_sql_workareas
  end

  def list_sql_child_cursors
    @instance       = prepare_param_instance
    @sql_id         = params[:sql_id].strip

    @filters = {
        :instance => @instance,
        :sql_id   => @sql_id
    }

    # Liste der Child-Cursoren
    @modus = 'GV$SQL'
    @sqls = fill_sql_area_list(@modus, @filters, 1000, nil)

    render_partial :list_sql_area
  end

  def list_bind_variables
    @instance       = prepare_param_instance
    @sql_id         = params[:sql_id]
    @child_number   = params[:child_number]  == '' ? nil : params[:child_number]
    @child_address  = params[:child_address] == '' ? nil : params[:child_address]

    # Bindevariablen des Cursors
    @binds = sql_select_all ["\
      SELECT /* Panorama-Tool Ramm */ c.Child_Number, c.Name, c.Position, c.DataType_String, c.Last_Captured,
             CASE c.DataType_String
               WHEN 'TIMESTAMP' THEN TO_CHAR(ANYDATA.AccessTimestamp(Value_AnyData), '#{sql_datetime_minute_mask}')
               WHEN 'DATE'      THEN TO_CHAR(TO_DATE(Value_String, 'MM/DD/YYYY HH24:MI:SS'), '#{sql_datetime_second_mask}')
             ELSE Value_String END Value_String,
             NLS_CHARSET_NAME(c.Character_SID) Character_Set, c.Precision, c.Scale, c.Max_Length,
             peek.Parse_Time, peek.Plan_Hash_Value,
             CASE peek.dty
               WHEN 1   THEN UTL_RAW.CAST_TO_VARCHAR2(HEXTORAW(peek.val))         -- VARCHAR2
               WHEN 96  THEN UTL_RAW.CAST_TO_VARCHAR2(HEXTORAW(peek.val))         -- CHAR
               WHEN 2   THEN TO_CHAR(UTL_RAW.CAST_TO_NUMBER(HEXTORAW(peek.val)))  -- NUMBER
               WHEN 12  THEN TO_CHAR(TO_DATE(                                  -- DATE (7 Byte)
                               TO_CHAR((TO_NUMBER(SUBSTR(peek.val,1,2),'XX')-100)*100
                                       + TO_NUMBER(SUBSTR(peek.val,3,2),'XX')-100,'FM0000')
                               ||TO_CHAR(TO_NUMBER(SUBSTR(peek.val,5,2),'XX'),'FM00')
                               ||TO_CHAR(TO_NUMBER(SUBSTR(peek.val,7,2),'XX'),'FM00')
                               ||TO_CHAR(TO_NUMBER(SUBSTR(peek.val,9,2),'XX')-1,'FM00')
                               ||TO_CHAR(TO_NUMBER(SUBSTR(peek.val,11,2),'XX')-1,'FM00')
                               ||TO_CHAR(TO_NUMBER(SUBSTR(peek.val,13,2),'XX')-1,'FM00'),
                               'YYYYMMDDHH24MISS'),'YYYY-MM-DD HH24:MI:SS')
             ELSE DECODE(peek.Val, NULL, NULL, 'raw: '||peek.val)
             END Peeked_Value
      FROM   gv$SQL_Bind_Capture c
      LEFT OUTER JOIN   (SELECT p.Inst_ID, p.SQL_ID, p.Child_Number, p.TimeStamp Parse_Time, p.Plan_Hash_Value, b.Pos, b.dty, b.val
                         FROM   gv$SQL_Plan p,
                                XMLTABLE('/other_xml/peeked_binds/bind'
                                 PASSING XMLTYPE(p.other_xml)
                                 COLUMNS pos NUMBER         PATH '@pos',
                                         nam VARCHAR2(128)  PATH '@nam',
                                         dty NUMBER         PATH '@dty',
                                         val VARCHAR2(4000) PATH '.') b
                         WHERE   p.Other_XML IS NOT NULL
                        ) peek ON peek.Inst_ID = c.Inst_ID AND peek.SQL_ID = c.SQL_ID AND peek.Child_Number = c.Child_Number AND peek.Pos = c.Position
      WHERE  c.Inst_ID = ?
      AND    c.SQL_ID  = ?
      #{" AND c.Child_Number  = ?" unless @child_number.nil?}
      #{" AND c.Child_Address = HEXTORAW(?)" unless @child_address.nil?}
      ORDER BY c.Position
      ", @instance, @sql_id ]
                                .concat(@child_number.nil?  ? [] : [@child_number])
                                .concat(@child_address.nil? ? [] : [@child_address])
    render_partial
  end

  def list_sql_shared_cursor
    @instance     = params[:instance]
    @sql_id       = params[:sql_id]

    # Dyn. Erstellen SQL aus Spalten-Info des Views gv$SQL_Shared_Cursor, um nicht alle Spalten kennen zu müssen

    @reasons = sql_select_all ["\
      SELECT /* Panorama-Tool Ramm */ * FROM gv$SQL_Shared_Cursor WHERE Inst_ID=? AND SQL_ID=?",
      @instance, @sql_id, @child_number]

    @reasons.each do |r|
      reasons = String.new        # Konkatenierte Strings mit Gründen
      r.each do |key, value|
        if key!="inst_id" && key!="sql_id" && key!="address" && key!="child_address" && key!="child_number" && key!="reason"
          reasons << "#{key}, "if value == 'Y'
        end
      end
      r["reasons"] = reasons   # Spalte im Result hinzufügen
    end

    render_partial
  end

  # Anzeige der offenen Cursor eines SQL
  def list_open_cursor_per_sql
    @instance     = prepare_param_instance
    @sql_id       = params[:sql_id]

    @open_cursors = sql_select_all ["\
       SELECT /* Panorama-Tool Ramm */
              o.*,
              s.SID,
              s.Serial# Serial_No,
              s.OSUser,
              s.Process,
              s.Machine,
              s.Program,
              s.Module,
              DECODE(o.SQL_ID, s.SQL_ID, 'Y', 'N') Stmt_Active
       FROM   gv$Open_Cursor o
       JOIN   gv$Session s ON s.Inst_ID = o.Inst_ID AND s.SAddr = o.SAddr AND s.SID = o.SID
       WHERE  o.Inst_ID = ?
       AND    o.SQL_ID  = ?
       ", @instance, @sql_id]

    render_partial
  end

  def list_sql_optimizer_env
    @instance                 = prepare_param_instance
    @sql_id                   = params[:sql_id]
    @child_number             = prepare_param_int :child_number
    @show_defaults            = prepare_param_boolean :show_defaults
    @update_area              = prepare_param :update_area

    where_string = String.new
    where_values = []

    if @child_number
      where_string << " AND Child_Number = ?"
      where_values << @child_number
    end

    where_string << " AND IsDefault = 'NO'" unless @show_defaults

    @envs        = sql_select_all ["\
      SELECT *
      FROM   gv$SQL_Optimizer_Env
      WHERE  Inst_ID = ?
      AND    SQL_ID = ?
      #{where_string}
      ORDER BY ID, Child_Number
      ", @instance, @sql_id].concat(where_values)

    render_partial
  end

  # SGA-Komponenten 
  def list_sga_components
    @instance        = prepare_param_instance
    @sums = sql_select_all ["\
      SELECT s.Inst_ID, s.Pool, s.Bytes, NULL Parameter, r.Resize_Ops#{", s.Con_ID" if get_db_version >= '12.1'}
      FROM   (
              SELECT /*+ NO_MERGE */ Inst_ID, NVL(Pool, Name) Pool, sum(Bytes) Bytes#{", Con_ID" if get_db_version >= '12.1'}
              FROM   gv$sgastat
              #{@instance ? "WHERE  Inst_ID = ?" : ""}
              GROUP BY Inst_ID, NVL(Pool, Name)#{", Con_ID" if get_db_version >= '12.1'}
             ) s
      LEFT OUTER JOIN (
              SELECT Inst_ID, Component, COUNT(*) Resize_Ops#{", Con_ID" if get_db_version >= '12.1'}
              FROM   (SELECT Inst_ID, CASE WHEN Component LIKE '%buffer cache' THEN 'buffer_cache' ELSE Component END Component#{", Con_ID" if get_db_version >= '12.1'}
                      FROM   gv$SGA_Resize_Ops
                     )
              GROUP BY Inst_ID, Component#{", Con_ID" if get_db_version >= '12.1'}
             ) r ON r.Inst_ID = s.Inst_ID AND r.Component = s.Pool#{" AND r.Con_ID = s.Con_ID" if get_db_version >= '12.1'}
      ORDER BY s.Bytes DESC
      ", @instance]

    @sums.each do |s|
      s['parameter'] =
          case s.pool
            when 'buffer_cache' then "db_block_buffers = #{ fn(sql_select_one(["SELECT Value FROM #{PanoramaConnection.system_parameter_table} WHERE Inst_ID = ? AND Name = ?", s.inst_id, 'db_block_buffers']))}, db_cache_size = #{fn(sql_select_one(["SELECT Value FROM #{PanoramaConnection.system_parameter_table} WHERE Inst_ID = ? AND Name = ?", s.inst_id, 'db_cache_size']))}"
            when 'java pool'    then "java_pool_size = #{   fn(sql_select_one(["SELECT Value FROM #{PanoramaConnection.system_parameter_table} WHERE Inst_ID = ? AND Name = ?", s.inst_id, 'java_pool_size']))}"
            when 'large pool'   then "large_pool_size = #{  fn(sql_select_one(["SELECT Value FROM #{PanoramaConnection.system_parameter_table} WHERE Inst_ID = ? AND Name = ?", s.inst_id, 'large_pool_size']))}"
            when 'log_buffer'   then "log_buffer = #{       fn(sql_select_one(["SELECT Value FROM #{PanoramaConnection.system_parameter_table} WHERE Inst_ID = ? AND Name = ?", s.inst_id, 'log_buffer']))}"
            when 'shared pool'  then "shared_pool_size = #{ fn(sql_select_one(["SELECT Value FROM #{PanoramaConnection.system_parameter_table} WHERE Inst_ID = ? AND Name = ?", s.inst_id, 'shared_pool_size']))}"
            when 'streams pool' then "streams_pool_size = #{fn(sql_select_one(["SELECT Value FROM #{PanoramaConnection.system_parameter_table} WHERE Inst_ID = ? AND Name = ?", s.inst_id, 'streams_pool_size']))}"
          end

    end

    @components = sql_select_iterator ["\
      SELECT *
      FROM GV$SGAStat
      #{@instance ? "WHERE  Inst_ID = ?" : ""}
      ORDER BY Bytes DESC", @instance]

    @objects = sql_select_iterator ["\
      SELECT /* Panorama-Tool Ramm */
        Inst_ID, Type, Namespace, DB_Link, Kept,
        SUM(Sharable_Mem)/(1024*1024)   Sharable_Mem_MB,
        SUM(Loads)                      Loads,
        SUM(Locks)                      Locks,
        SUM(Pins)                       Pins,
        SUM(Invalidations)              Invalidations,
        COUNT(*)                        Counts,
        COUNT(DISTINCT Owner||'.'||Name) Count_Distinct
      FROM GV$DB_Object_Cache
      #{@instance ? "WHERE  Inst_ID = ?" : ""}
      GROUP BY Inst_ID, Type, Namespace, DB_Link, Kept
      ORDER BY 6 DESC", @instance]


    render_partial
  end

  def list_resize_ops_per_component
    @instance        = prepare_param_instance
    @pool            = params[:pool]

    where_string = "Inst_ID = ? AND "
    where_values = [@instance]

    if @pool == 'buffer_cache'
      where_string << "Component LIKE '%buffer cache'"
    else
      where_string << "Component = ?"
      where_values << @pool
    end

    @ops = sql_select_iterator [
        "SELECT *
         FROM   gv$SGA_Resize_Ops
         WHERE  #{where_string}
         ORDER BY Start_Time
        ", ].concat(where_values)

    render_partial
  end

  def list_db_cache_content
    @instance        = prepare_param_instance
    raise PopupMessageException.new("Instance must be set") unless @instance
    @show_partitions = params[:show_partitions]
    @sysdate = (sql_select_all "SELECT SYSDATE FROM DUAL")[0].sysdate
    @db_cache_global_sums = sql_select_all ["
      SELECT /* Panorama-Tool Ramm */
             x.Status, SUM(Blocks) Blocks,
             SUM(x.Blocks * ts.BlockSize)/(1024*1024) MB_Total
      FROM   (SELECT Inst_ID, Status, TS#, Count(*) Blocks
              FROM GV$BH
              WHERE Inst_ID=?
              GROUP BY Inst_ID, Status, TS#
             ) x
      #{PanoramaConnection.autonomous_database? ?
        "CROSS JOIN (SELECT #{PanoramaConnection.db_blocksize} Blocksize FROM DUAL) ts" : # No access on sys.TS$ for autonomous DB. Use default blocksize
        "LEFT OUTER JOIN   sys.TS$ ts ON ts.TS# = x.TS#"
      }
      GROUP BY x.Inst_ID, x.Status
      ", @instance]

    total = { status: 'Total', mb_total: 0, blocks: 0}.extend(SelectHashHelper)
    @total_status_blocks = 0                  # Summation der Blockanzahl des Caches
    @db_cache_global_sums.each do |s|
      total[:mb_total]  += s.mb_total
      total[:blocks]    += s.blocks
      @total_status_blocks += s.blocks
    end
    @db_cache_global_sums << total


    # Konkrete Objekte im Cache
    @objects = sql_select_all ["
      WITH BH AS (SELECT /*+ NO_MERGE MATERIALIZE*/
                         ObjD, TS#,
                         Count(*) Blocks,
                         SUM(DECODE(Dirty,'Y',1,0))  DirtyBlocks,
                         SUM(DECODE(Temp,'Y',1,0))   TempBlocks,
                         SUM(DECODE(Ping,'Y',1,0))   Ping,
                         SUM(DECODE(Stale,'Y',1,0))  Stale,
                         SUM(DECODE(Direct,'Y',1,0)) Direct,
                         SUM(Forced_Reads)           Forced_Reads,
                         SUM(Forced_Writes)          Forced_Writes,
                         SUM(DECODE(Status, 'cr', 1, 0))    Status_cr,
                         SUM(DECODE(Status, 'pi', 1, 0))    Status_pi,
                         SUM(DECODE(Status, 'read', 1, 0))    Status_read,
                         SUM(DECODE(Status, 'scur', 1, 0))    Status_scur,
                         SUM(DECODE(Status, 'xcur', 1, 0))    Status_xcur
                  FROM   GV$BH
                  WHERE  Status != 'free'  /* dont show blocks of truncated tables */
                  AND   Inst_ID = ?
                  GROUP BY ObjD, TS#
      ),
      Plan_SQLs AS (SELECT /*+ NO_MERGE MATERIALIZE */ o.Owner, o.Object_Name,
                           COUNT(DISTINCT p.SQL_ID) SQL_ID_Count
                    FROM   gv$SQL_Plan p
                    JOIN   DBA_Objects o ON o.Object_ID = p.Object#
                    WHERE  p.Object# IS NOT NULL
                    AND    p.Inst_ID = ?
                    GROUP BY o.Owner, o.Object_Name
                   ),
      Tablespaces AS (SELECT /*+ NO_MERGE MATERIALIZE */ t.ts#, t.Name, d.Block_Size BlockSize
                             FROM   v$Tablespace t
                             JOIN   DBA_Tablespaces d ON d.Tablespace_Name = t.Name
                     )
      SELECT /* Panorama-Tool Ramm */
             NVL(o.Owner,'[UNKNOWN]') Owner,
             NVL(o.Object_Name,'TS='||ts.Name) Object_Name,
             #{@show_partitions=="1" ? "o.SubObject_Name" : "''"} SubObject_Name,
             MIN(o.Object_Type) Object_Type,  -- MIN statt Aufnahme in GROUP BY
             MIN(CASE WHEN o.Object_Type LIKE 'INDEX%' THEN
                       (SELECT Table_Owner||'.'||Table_Name FROM DBA_Indexes i WHERE i.Owner = o.Owner AND i.Index_Name = o.Object_Name)
             ELSE NULL END) Table_Name, -- MIN statt Aufnahme in GROUP BY
             NVL(MIN(sqls.SQL_ID_Count),0)  SQL_ID_Count,
             SUM(bh.Blocks * ts.BlockSize) / (1024*1024) Size_MB,
             SUM(bh.Blocks)      Blocks,
             SUM(bh.DirtyBlocks) DirtyBlocks,
             SUM(bh.TempBlocks)  TempBlocks,
             SUM(bh.Ping)        Ping,
             SUM(bh.Stale)       Stale,
             SUM(bh.Direct)      Direct,
             SUM(Forced_Reads)   Forced_Reads,
             SUM(Forced_Writes)  Forced_Writes,
             SUM(Status_cr)      Status_cr,
             SUM(Status_pi)      Status_pi,
             SUM(Status_read)    Status_read,
             SUM(Status_scur)    Status_scur,
             SUM(Status_xcur)    Status_xcur
      FROM   BH
      LEFT OUTER JOIN DBA_Objects o  ON o.Data_Object_ID = bh.ObjD
      LEFT OUTER JOIN Tablespaces ts ON ts.TS# = bh.TS#
      LEFT OUTER JOIN Plan_SQLs sqls ON sqls.Owner = o.Owner AND sqls.Object_Name = o.Object_Name
      GROUP BY NVL(o.Owner,'[UNKNOWN]'), NVL(o.Object_Name,'TS='||ts.Name)#{@show_partitions=="1" ? ", o.SubObject_Name" : ""}
      ORDER BY 7 DESC", @instance, @instance]
    @total_blocks = 0                  # Summation der Blockanzahl des Caches
    @objects.each do |o|
      @total_blocks += o.blocks
    end

    render_partial
  end # list_db_cache_content

  def show_using_sqls
    @object_owner       = prepare_param :ObjectOwner
    @object_name        = prepare_param :ObjectName
    @instance           = prepare_param_instance
    @object_type_prefix = prepare_param :object_type_prefix                     # LIKE-comparison with following %

    wherestr = "p.Object_Name LIKE UPPER(?)".dup
    whereval = [@object_name]

    if @object_owner
      wherestr << " AND p.Object_Owner=UPPER(?)"
      whereval << @object_owner
    end

    if @instance
      wherestr << " AND p.Inst_ID=?"
      whereval << @instance
    end

    if @object_type_prefix
      wherestr << " AND p.Object_Type LIKE ?||'%'"
      whereval << @object_type_prefix
    end

    # in Oracle 19.6 Select from gv$SQL ord gv$SQL_Plan shows cardinality of 1 => NESTED LOOP
    @sqls = sql_select_all ["
       SELECT /*+ USE_HASH(p s) */ s.Inst_ID, SUBSTR(s.SQL_TEXT,1,100) SQL_Text,
              s.Executions, s.Fetches, TO_DATE(s.First_Load_Time, 'YYYY-MM-DD/HH24:MI:SS') First_load_time,
              s.Parsing_Schema_Name,
              TO_DATE(s.Last_Load_Time, 'YYYY-MM-DD/HH24:MI:SS') last_load_time,
              s.Last_Active_Time,
              s.ELAPSED_TIME/1000000 ELAPSED_TIME_SECS,
              (s.ELAPSED_TIME/1000000) / DECODE(s.EXECUTIONS, 0, 1, s.EXECUTIONS) ELAPSED_TIME_SECS_PER_EXECUTE,
              ROUND(s.CPU_TIME / 1000000, 3) CPU_TIME_SECS,
              s.DISK_READS,
              s.DISK_READS / DECODE(s.EXECUTIONS, 0, 1, s.EXECUTIONS) DISK_READS_PER_EXECUTE,
              s.BUFFER_GETS,
              s.BUFFER_GETS / DECODE(s.EXECUTIONS, 0, 1, s.EXECUTIONS) BUFFER_GETS_PER_EXEC,
              s.ROWS_PROCESSED,
              s.Rows_Processed / DECODE(s.EXECUTIONS, 0, 1, s.EXECUTIONS) Rows_Processed_PER_EXECUTE,
              s.SQL_ID, s.Child_Number,
              p.operation, p.options, p.access_predicates, p.Search_Columns, p.Filter_Predicates, p.Cost, p.Cardinality, p.CPU_Cost, p.IO_Cost, p.Bytes, p.Partition_Start, p.Partition_Stop, p.Partition_ID, p.Time,
              pp.Filter_Predicates Parent_Filter
       FROM gV$SQL_Plan p
       JOIN gv$SQL s     ON  s.SQL_ID          = p.SQL_ID
                         AND s.Plan_Hash_Value = p.Plan_Hash_Value
                         AND s.Inst_ID         = p.Inst_ID
                         AND s.Child_Number    = p.Child_Number
       LEFT OUTER JOIN DBA_Indexes ix ON  ix.Owner      = p.Object_Owner
                                      AND ix.Index_Name = p.Object_Name
       /* Show the possible parent table access line of an index access */
       LEFT OUTER JOIN gV$SQL_Plan pp ON  pp.Inst_ID          = p.Inst_ID
                                      AND pp.SQL_ID           = p.SQL_ID
                                      AND pp.Child_Number     = p.Child_Number
                                      AND pp.Plan_Hash_Value  = p.Plan_Hash_Value
                                      AND pp.ID               = p.Parent_ID
                                      AND pp.Operation        = 'TABLE ACCESS'
                                      AND pp.Options          LIKE 'BY INDEX ROWID%'
                                      AND p.Operation         LIKE 'INDEX%'
                                      AND (p.Options LIKE 'RANGE SCAN%' OR p.Options LIKE 'SKIP SCAN%')
                                      /* Ensure that the parent line is an table access for the table of the index */
                                      AND pp.Object_Name = ix.Table_Name
       WHERE #{wherestr}
       ORDER BY s.Elapsed_Time DESC"].concat whereval

    @access_used          = @sqls.select {|s| !s.access_predicates.nil?}.count > 0
    @search_columns_used  = @sqls.select {|s| s.search_columns > 0 }.count > 0
    @parent_filter_used   = @sqls.select {|s| !s.parent_filter.nil?}.count > 0
    render_partial
  end

  def list_cursor_memory
    @instance =  prepare_param_instance
    @sid      =  params[:sid].to_i
    @serial_no = params[:serial_no].to_i
    @sql_id   = params[:sql_id]

        @workareas = sql_select_all ["
      SELECT /*+ ORDERED USE_HASH(s wa) */
             *
      FROM   gv$SQL_Workarea wa
      WHERE  wa.Inst_ID=? AND wa.SQL_ID=?
      ", @instance, @sql_id]

    render_partial
  end


  def list_compare_execution_plans
    @instance_1 = params[:instance_1].to_i
    @instance_2 = params[:instance_2].to_i
    @sql_id_1 = params[:sql_id_1]
    @sql_id_2 = params[:sql_id_2]
    @child_number_1 = params[:child_number_1].to_i
    @child_number_2 = params[:child_number_2].to_i

    @plan_count = sql_select_one ["\
            SELECT /* Panorama-Tool Ramm */ COUNT(DISTINCT Plan_Hash_Value)
            FROM  gV$SQL_Plan p
            WHERE (    Inst_ID      = ?
                   AND SQL_ID       = ?
                   AND Child_Number = ?
                  )
            OR    (    Inst_ID      = ?
                   AND SQL_ID       = ?
                   AND Child_Number = ?
                  )
            ",
            @instance_1, @sql_id_1, @child_number_1, @instance_2, @sql_id_2, @child_number_2
            ]

    plans = sql_select_all ["\
        SELECT /* Panorama-Tool Ramm */
          Inst_ID, SQL_ID, Child_Number,
          Operation, Options, Object_Owner, Object_Name, Object_Type, Optimizer, Other_Tag,
          Depth, Access_Predicates, Filter_Predicates, temp_Space, Distribution,
          ID, Parent_ID,
          Count(*) OVER (PARTITION BY p.Parent_ID, p.Operation, p.Options, p.Object_Owner,    -- p.ID nicht abgleichen, damit Verschiebungen im Plan toleriert werden
                        CASE WHEN p.Object_Name LIKE ':TQ%'
                          THEN 'Hugo'
                          ELSE p.Object_Name END,
                        p.Other_Tag, p.Depth,
                        p.Access_Predicates, p.Filter_Predicates, p.Distribution
          ) Version_Orange_Count,
          Count(*) OVER (PARTITION BY p.Parent_ID, p.Operation, p.Options, p.Object_Owner,     -- p.ID nicht abgleichen, damit Verschiebungen im Plan toleriert werden
                        CASE WHEN p.Object_Name LIKE ':TQ%'
                          THEN 'Hugo'
                          ELSE p.Object_Name END,
                       p.Depth
          ) Version_Red_Count
        FROM  gV$SQL_Plan p
        WHERE (    Inst_ID      = ?
               AND SQL_ID       = ?
               AND Child_Number = ?
              )
        OR    (    Inst_ID      = ?
               AND SQL_ID       = ?
               AND Child_Number = ?
              )
        ORDER BY ID",
        @instance_1, @sql_id_1, @child_number_1, @instance_2, @sql_id_2, @child_number_2
        ]

    @plan_1, @plan_2 = [], []
    plans.each do |p|
      @plan_1 << p if p.inst_id == @instance_1 && p.sql_id == @sql_id_1 && p.child_number == @child_number_1
      @plan_2 << p if p.inst_id == @instance_2 && p.sql_id == @sql_id_2 && p.child_number == @child_number_2
    end

    render_partial
  end

  # Result Cache
  def list_result_cache
    if get_db_version < "11.1"
      show_popup_message 'This funktion is available only for Oracle 11g and above!'
      return
    end

    if params[:commit] == 'Show invalidations'
      list_result_cache_invalidations
    else
      list_result_cache_content
    end
  end

  def list_result_cache_invalidations
    @dependencies = sql_select_iterator "\
      SELECT d.Inst_ID, d.Status, d.Name, d.Creation_Timestamp, u.UserName, d.Depend_Count, d.SCN Invalidation_SCN, d.Invalidations,
             (SELECT UserName FROM DBA_Users WHERE User_ID = r.Min_User_ID) Min_Creator,
             (SELECT UserName FROM DBA_Users WHERE User_ID = r.Max_User_ID) Max_Creator,
             CASE WHEN r.Creator_Count > 1 THEN '< '||r.Creator_Count||' >' ELSE (SELECT UserName FROM DBA_Users WHERE User_ID = r.Max_User_ID) END Creator,
             r.*
      FROM   gv$Result_Cache_Objects d
      LEFT OUTER JOIN (SELECT dd.Inst_ID, dd.depend_ID, r.Status Result_Status, r.Name Result_Name, RAWTOHEX(r.Name) Result_Hex_Name, r.Namespace Result_Namespace,
                               COUNT(*)                     Result_Count,
                               SUM(Space_Overhead)/1024     Space_Overhead_KB,
                               SUM(Space_Unused)/1024       Space_Unused_KB,
                               MIN(Creation_Timestamp)      Min_CreationTS,
                               MAX(Creation_Timestamp)      Max_CreationTS,
                               MIN(Creator_UID) KEEP (DENSE_RANK FIRST ORDER BY Creation_Timestamp) Min_User_ID,
                               MAX(Creator_UID) KEEP (DENSE_RANK LAST  ORDER BY Creation_Timestamp) Max_User_ID,
                               COUNT(DISTINCT Creator_UID)  Creator_Count,
                               MAX(Depend_Count)            Depend_Count,
                               SUM(Block_Count)             Block_Count,
                               SUM(Pin_Count)               Pin_Count,
                               SUM(Scan_Count)              Scan_Count,
                               MIN(Row_Size_Min)            Row_Size_Min,
                               MAX(Row_Size_Max)            Row_Size_Max,
                               SUM(Row_Size_Avg*Row_Count)/DECODE(SUM(Row_Count), 0, 1, SUM(Row_Count))   Row_Size_Avg,
                               SUM(Build_Time)              Build_Time
                       FROM   gV$RESULT_CACHE_DEPENDENCY dd
                       LEFT OUTER JOIN gv$Result_Cache_Objects r ON r.Inst_ID = dd.Inst_ID AND r.ID = dd.Result_ID
                       GROUP BY dd.Inst_ID, dd.depend_ID, r.Status, r.Name, r.Namespace
                      ) r ON r.Inst_ID = d.Inst_ID AND r.Depend_ID = d.ID
      LEFT OUTER JOIN DBA_Users u ON u.User_ID = d.Creator_UID
      WHERE  d.Type = 'Dependency'
      AND    d.Invalidations > 0
      ORDER BY d.Invalidations DESC"

    render_partial :list_result_cache_invalidations
  end

  def list_result_cache_content
    @instance        = prepare_param_instance

    @sums = sql_select_all ["\
          SELECT /* Panorama-Tool Ramm */
                 s.Inst_ID, s.Space_Bytes, ms.Value Max_Size
          FROM   (SELECT
                         o.Inst_ID, SUM(Space_Overhead) + SUM(Space_Unused) Space_Bytes
                  FROM   gv$Result_Cache_Objects o
                  WHERE  Type = 'Result'
                  #{@instance ? " AND Inst_ID = ?" : ""}
                  GROUP BY Inst_ID
                 ) s
          JOIN   #{PanoramaConnection.system_parameter_table} ms ON ms.Inst_ID = s.Inst_ID AND ms.Name = 'result_cache_max_size'
          ", @instance]

    @usage = sql_select_all ["\
      SELECT /* Panorama-Tool Ramm */
             o.*,
             (SELECT UserName FROM DBA_Users WHERE User_ID = o.Min_User_ID) Min_Creator,
             (SELECT UserName FROM DBA_Users WHERE User_ID = o.Max_User_ID) Max_Creator,
             CASE WHEN Creator_Count > 1 THEN '< '||Creator_Count||' >' ELSE (SELECT UserName FROM DBA_Users WHERE User_ID = o.Max_User_ID) END Creator
      FROM   (SELECT
                     o.Inst_ID, o.Status, o.Name, RAWTOHEX(o.Name) Hex_Name, o.NameSpace,
                     COUNT(*)                     Result_Count,
                     SUM(Space_Overhead)/1024     Space_Overhead_KB,
                     SUM(Space_Unused)/1024       Space_Unused_KB,
                     MIN(Creation_Timestamp)      Min_CreationTS,
                     MAX(Creation_Timestamp)      Max_CreationTS,
                     MIN(Creator_UID) KEEP (DENSE_RANK FIRST ORDER BY Creation_Timestamp) Min_User_ID,
                     MAX(Creator_UID) KEEP (DENSE_RANK LAST  ORDER BY Creation_Timestamp) Max_User_ID,
                     COUNT(DISTINCT Creator_UID)  Creator_Count,
                     MAX(Depend_Count)            Depend_Count,
                     SUM(Block_Count)             Block_Count,
                     SUM(Pin_Count)               Pin_Count,
                     SUM(Scan_Count)              Scan_Count,
                     MIN(Row_Size_Min)            Row_Size_Min,
                     MAX(Row_Size_Max)            Row_Size_Max,
                     SUM(Row_Size_Avg*Row_Count)/DECODE(SUM(Row_Count), 0, 1, SUM(Row_Count))   Row_Size_Avg,
                     SUM(Build_Time)              Build_Time
              FROM   gv$Result_Cache_Objects o
              WHERE  Type = 'Result'
              #{@instance ? " AND Inst_ID = ?" : ""}
              GROUP BY Inst_ID, Status, Name, NameSpace
            ) o
      ORDER BY Space_Overhead_KB+Space_Unused_KB DESC", @instance]

    render_partial :list_result_cache
  end

  def list_result_cache_single_results
    @instance   = params[:instance]
    @status     = params[:status]
    @name       = params[:name]
    @hex_name   = params[:hex_name]                                             # Name may contain binary 0000..
    @namespace  = params[:namespace]

    @results = sql_select_all ["\
      SELECT /* Panorama-Tool Ramm */
             o.*,
             u.UserName
      FROM   gv$Result_Cache_Objects o
      LEFT OUTER JOIN DBA_Users u ON u.User_ID = o.Creator_UID
      WHERE  Inst_ID        = ?
      AND    Status         = ?
      AND    RAWTOHEX(Name) = ?
      AND    NameSpace      = ?
      AND    Type           = 'Result'
      ", @instance, @status, @hex_name,@namespace]

    render_partial
  end

  def list_result_cache_dependencies_by_id
    @instance   = params[:instance]
    @id         = params[:id]
    @status     = params[:status]
    @name       = params[:name]
    @namespace  = params[:namespace]

    @dependencies =  sql_select_all ["\
      SELECT /* Panorama-Tool Ramm */
             o.*,
             u.UserName,
             j.Object_Type
      FROM   gV$RESULT_CACHE_DEPENDENCY d
      JOIN   gv$Result_Cache_Objects o ON o.Inst_ID = d.Inst_ID AND o.ID = d.Depend_ID
      LEFT OUTER JOIN DBA_Users u ON u.User_ID = o.Creator_UID
      LEFT OUTER JOIN DBA_objects j ON j.Object_ID = o.Object_No
      WHERE  d.Inst_ID    = ?
      AND    d.Result_ID  = ?
      AND    o.Type       = 'Dependency'
      ", @instance, @id]

    render_partial :list_result_cache_dependencies
  end

  def list_result_cache_dependencies_by_name
    @instance   = params[:instance]
    @id         = prepare_param(:id)
    @status     = params[:status]
    @name       = params[:name]
    @hex_name   = params[:hex_name]                                             # Name may contain binary 0000..
    @namespace  = params[:namespace]

    @dependencies =  sql_select_all ["\
      SELECT /* Panorama-Tool Ramm */
             o.*,
             u.UserName,
             j.Object_Type
      FROM   (SELECT /*+ NO_MERGE */ d.Inst_ID, d.Depend_ID
              FROM  gv$Result_Cache_Objects r
              JOIN  gV$RESULT_CACHE_DEPENDENCY d ON d.Inst_ID = r.Inst_ID AND d.Result_ID = r.ID
              WHERE r.Inst_ID         = ?
              AND   r.Status          = ?
              AND   RAWTOHEX(r.Name)  = ?
              AND   r.NameSpace       = ?
              GROUP BY d.Inst_ID, d.Depend_ID
             ) d
      JOIN   gv$Result_Cache_Objects o ON o.Inst_ID = d.Inst_ID AND o.ID = d.Depend_ID
      LEFT OUTER JOIN DBA_Users u ON u.User_ID = o.Creator_UID
      LEFT OUTER JOIN DBA_objects j ON j.Object_ID = o.Object_No
      WHERE  o.Type       = 'Dependency'
      ", @instance, @status, @hex_name, @namespace]


    render_partial :list_result_cache_dependencies
  end

  def list_result_cache_dependents
    @instance   = params[:instance]
    @id         = params[:id]                     # ID des Dependency-Records in gv$Result_Cache_Objects
    @status     = params[:status]
    @name       = params[:name]                   # Name der Dependency
    @namespace  = params[:namespace]


    @results = sql_select_all ["\
      SELECT /* Panorama-Tool Ramm */
             o.*,
             u.UserName
      FROM   gV$RESULT_CACHE_DEPENDENCY d
      JOIN   gv$Result_Cache_Objects o ON o.Inst_ID = d.Inst_ID AND o.ID = d.Result_ID
      LEFT OUTER JOIN DBA_Users u ON u.User_ID = o.Creator_UID
      WHERE  d.Inst_ID    = ?
      AND    d.Depend_ID  = ?
      AND    o.Type      = 'Result'
      ", @instance, @id]

    render_partial :list_result_cache_single_results
  end

  def list_db_cache_advice_historic
    @instance = prepare_param_instance
    unless @instance
      show_popup_message "Instance number should not be empty"
      return
    end

    save_session_time_selection  # werte in session puffern in @time_selection_start, @time_selection_end

    get_instance_min_max_snap_id(@time_selection_start, @time_selection_end, @instance)   # @min_snap_id, @max_snap_id belegen

    rows = sql_select_all ["SELECT *
                            FROM   (
                                    SELECT ss.Begin_Interval_Time, h.Snap_ID,
                                           h.Size_For_Estimate Buffer_Cache_MB,
                                           ROUND(h.Size_Factor,1) Size_Factor,
                                           h.Physical_Reads -  LAG(h.Physical_Reads,    1, Physical_Reads)     OVER (PARTITION BY h.Instance_Number, Size_Factor ORDER BY h.Snap_ID) Phys_Reads_Delta
                                           FROM   DBA_Hist_DB_Cache_Advice h
                                           JOIN   DBA_Hist_Snapshot ss ON ss.DBID=h.DBID AND ss.Instance_Number=h.Instance_Number AND ss.Snap_ID=h.Snap_ID
                                           WHERE  h.DBID            = ?
                                           AND    h.Instance_Number = ?
                                           AND    h.Snap_ID         BETWEEN ? AND ?
                                   )
                            WHERE Snap_ID >= ?
                            ORDER BY snap_id, Size_Factor
                           ", prepare_param_dbid, @instance, @min_snap_id-1, @max_snap_id, @min_snap_id]

    results = []
    columns = {}

    if rows.count > 0     # letzten Record sichern
      res = {"begin_interval_time" => rows[0].begin_interval_time}
      rows.each do |r|
        if res["begin_interval_time"] != r.begin_interval_time
          res.extend SelectHashHelper
          results << res
          res = {"begin_interval_time" => r.begin_interval_time}                # Neuer Result-Record
        end
        res[r.buffer_cache_mb] = r.phys_reads_delta
        columns[r.size_factor] = r.buffer_cache_mb                              # Existenz der Spalte merken
        if r.size_factor == 1                                                   # Merken der Ist-Werte (size_factor=1)
          res["phys_reads_delta_1"] = r.phys_reads_delta
          res["buffer_cache_mb_1"]  = r.buffer_cache_mb
        end
      end
      res.extend SelectHashHelper
      results << res
    end


    column_options =
        [
            {:caption=>"Start",       :data=>proc{|rec| localeDateTime(rec.begin_interval_time)},              :title=>"Start of considered time slice", :plot_master_time => true},
        ]

    columns.each do |key, value|
      column_options << {:caption=>key.to_s,       :data=>proc{|rec| fn(rec[value])},     :title => "Estimated number of physical (non-cached) reads if cache size would be #{fn(value)} MB (factor #{key})", :data_title=>proc{|rec|"%t instead of #{fn(rec.buffer_cache_mb_1)} MB (#{fn(rec[value]*100.0/rec.phys_reads_delta_1) if rec[value] && rec.phys_reads_delta_1 && rec.phys_reads_delta_1 > 0} % compared to actual number)"} }
    end

    output = gen_slickgrid(results, column_options, {
        :caption => "Estimated number of read requests if size of DB buffer cache is changed with factor x",
        :max_height => 450,
        :multiple_y_axes => false
    })

    respond_to do |format|
      format.html {render :html => output }
    end
  end

  # List cache-Entries of object
  def list_db_cache_by_object
    @owner       = params[:owner]
    @object_name = params[:object_name]

    @caches = sql_select_all ["
      WITH Tablespaces AS (SELECT /*+ NO_MERGE MATERIALIZE */ DISTINCT v.TS#, v.Name, t.Block_Size
                           FROM   v$Tablespace v
                           JOIN   DBA_Tablespaces t ON t.Tablespace_Name = v.Name
                          )
      SELECT x.Inst_ID, Owner, Object_Name, SubObject_Name, Object_Type,
             SUM(x.Blocks * ts.Block_Size)/(1024*1024) MB_Total,
             SUM(x.Blocks * ts.Block_Size)/(SELECT Value FROM gv$SGA s WHERE s.Inst_ID = x.Inst_ID AND s.Name = 'Database Buffers')*100 Pct,
             SUM(Blocks) Blocks,
             SUM(Dirty)  Dirty,
             SUM(xcur)   xcur,
             SUM(scur)   scur,
             SUM(cr)     cr,
             SUM(read)   read
      FROM   (
              SELECT o.Owner, o.Object_Name, o.SubObject_Name, o.Object_Type, c.Inst_ID, TS#, COUNT(*) Blocks,
                     SUM(DECODE(c.Dirty, 'Y', 1, 0)) Dirty,
                     SUM(DECODE(c.Status, 'xcur', 1, 0)) xcur,
                     SUM(DECODE(c.Status, 'scur', 1, 0)) scur,
                     SUM(DECODE(c.Status, 'cr', 1, 0)) cr,
                     SUM(DECODE(c.Status, 'read', 1, 0)) read
              FROM   (SELECT /*+ NO_MERGE */ *
                      FROM   (
                              SELECT Owner, Object_Name, SubObject_Name, Object_Type, Data_Object_ID
                              FROM   DBA_Objects
                              WHERE  Owner = ? AND Object_Name = ?
                              UNION ALL   /* Include all indexes of a table if object is a table */
                              SELECT Owner, Object_Name, SubObject_Name, Object_Type, Data_Object_ID
                              FROM   DBA_Objects
                              WHERE (Owner, Object_Name) IN (SELECT Owner, Index_Name FROM DBA_Indexes WHERE Table_Owner = ? AND Table_Name = ?)
                             )
                     ) o
              JOIN   gv$BH c ON c.Objd = o.Data_Object_ID
              WHERE  c.Status != 'free'  /* dont show blocks of truncated tables or after flush buffer_cache */
              GROUP BY c.Inst_ID, TS#, o.Owner, o.Object_Name, o.SubObject_Name, o.Object_Type
             ) x
      JOIN   Tablespaces ts ON ts.TS# = x.TS#
      GROUP BY Inst_ID, Owner, Object_Name, SubObject_Name, Object_Type
      ORDER BY MB_Total DESC
    ", @owner, @object_name, @owner, @object_name]

    render_partial :list_db_cache_by_object_id
  end

  def list_sql_area_memory
    @instance = params[:instance]
    @max_rows_in_result=1000

    @sga_mems = sql_select_iterator ["
      SELECT CASE WHEN RowNum < #{@max_rows_in_result} THEN SQL_ID ELSE '[ Others ]' END                   SQL_ID,
             MIN(CASE WHEN RowNum < #{@max_rows_in_result} THEN SQL_Text ELSE '[ Others ]' END)            SQL_Text,
             MIN(CASE WHEN RowNum < #{@max_rows_in_result} THEN Parsing_Schema_Name ELSE '[ Others ]' END) Parsing_Schema_Name,
             SUM(Sharable_Mem)/1024                                                                        Sharable_Mem_KB,
             SUM(Persistent_Mem)/1024                                                                      Persistent_Mem_KB,
             SUM(Runtime_Mem)/1024                                                                         Runtime_Mem_KB,
             COUNT(*)                                                                                      Record_Count
      FROM   (SELECT SQL_ID, SUBSTR(SQL_Text, 1, 40) SQL_Text, Parsing_Schema_Name, Sharable_Mem, Persistent_Mem, Runtime_Mem
              FROM   gv$SQLArea
              WHERE  Inst_ID = ?
              ORDER BY Sharable_Mem DESC
             )
      GROUP BY CASE WHEN RowNum < #{@max_rows_in_result} THEN SQL_ID ELSE '[ Others ]' END
      ORDER BY 4 DESC
    ", @instance]

    render_partial
  end

  def list_object_cache_detail
    @instance   = params[:instance]
    @type       = params[:type]
    @namespace  = params[:namespace]
    @db_link    = params[:db_link]
    @kept       = params[:kept]
    @max_rows_in_result=1000
    @order_by   = params[:order_by]

    raise "Unsupported order_by value '#{@order_by}'" unless ['sharable_mem', 'record_count'].include? @order_by

    @object_caches = sql_select_iterator ["
      SELECT *
      FROM   (
              SELECT SUM(Sharable_Mem)  Sharable_Mem,
                     SUM(Record_Count)  Record_Count,
                     SUM(Child_Latches) Child_Latches,
                     SUM(Loads)         Loads,
                     SUM(Locks)         Locks,
                     SUM(Pins)          Pins,
                     SUM(Invalidations) Invalidations,
                     CASE WHEN RowNum < #{@max_rows_in_result} THEN Owner ELSE '[ Others ]' END Owner,
                     CASE WHEN RowNum < #{@max_rows_in_result} THEN Name  ELSE '[ Others ]' END Name
              FROM   (SELECT *
                      FROM   (SELECT Owner, Name,
                                     SUM(Sharable_Mem)            Sharable_Mem,
                                     COUNT(*)                     Record_Count,
                                     COUNT(DISTINCT Child_Latch)  Child_Latches,
                                     SUM(Loads)                   Loads,
                                     SUM(Locks)                   Locks,
                                     SUM(Pins)                    Pins,
                                     SUM(Invalidations)           Invalidations
                              FROM   gv$DB_Object_Cache
                              WHERE  Inst_ID    = ?
                              AND    Type       = ?
                              AND    Namespace  = ?
                              AND    DECODE(DB_Link, ?, 1, 0) = 1
                              AND    Kept       = ?
                              GROUP BY Owner, Name
                             )
                      ORDER BY #{@order_by} DESC
                     )
              GROUP BY CASE WHEN RowNum < #{@max_rows_in_result} THEN Owner ELSE '[ Others ]' END, CASE WHEN RowNum < #{@max_rows_in_result} THEN Name  ELSE '[ Others ]' END
             )
      ORDER BY #{@order_by} DESC
    ", @instance, @type, @namespace, @db_link, @kept]

    render_partial
  end

  def show_sql_plan_management
    @profile_count = nil
    @profile_count = sql_select_one "SELECT COUNT(*) FROM DBA_SQL_Profiles" if get_db_version >= '10.1'

    @baseline_count = nil
    @baseline_count = sql_select_one "SELECT COUNT(*) FROM DBA_SQL_Plan_Baselines" if get_db_version >= '11.1'

    @outline_count = sql_select_one "SELECT COUNT(*) FROM DBA_Outlines"

    @translation_count = nil
    @translation_count = sql_select_one "SELECT COUNT(*) FROM DBA_SQL_Translations" if get_db_version >= '12.1'

    @patches_count = nil
    @patches_count = sql_select_one "SELECT COUNT(*) FROM DBA_SQL_Patches" if get_db_version >= '11.1'

    @tuning_advisor_tasks_count = sql_select_one "SELECT COUNT(*) FROM DBA_Advisor_Tasks WHERE Advisor_Name = 'SQL Tuning Advisor'"

    render_partial
  end

  def list_sql_management_config
    sql_management_config = sql_select_all "SELECT * FROM DBA_SQL_Management_Config"

    column_options = []
    record = {}

    sql_management_config.each do |rec|
      record[rec.parameter_name] = rec.parameter_value

      column_options << {:caption=>rec.parameter_name.gsub('_', ' '),  :data=>proc{|irec| irec[rec.parameter_name]}, :title=>rec.parameter_name}
    end

    @sql_management_config = gen_slickgrid([record], column_options, :caption => "Config data from DBA_SQL_Management_Config", width: :auto)

    render html: gen_slickgrid([record], column_options, :caption => "Config data from DBA_SQL_Management_Config", width: :auto)
  end

  # Existierende SQL-Profiles
  def show_profiles
    @force_matching_signature = prepare_param(:force_matching_signature)
    @exact_matching_signature = prepare_param(:exact_matching_signature)
    @sql_profile              = prepare_param(:sql_profile)
    @update_area              = prepare_param(:update_area)

    where_string = String.new
    where_values = []
    @caption = "SQL profiles from DBA_SQL_Profiles".dup
    @single_sql = false                                                         # look for whole DB

    if @force_matching_signature && @exact_matching_signature
      where_string << "WHERE  (p.Force_Matching = 'NO' AND p.Signature = TO_NUMBER(?)) OR  (p.Force_Matching = 'YES' AND p.Signature = TO_NUMBER(?)) "
      where_values << @exact_matching_signature.to_s                            # dont show real numeriv value, not xEy
      where_values << @force_matching_signature.to_s                            # dont show real numeriv value, not xEy
      @single_sql = true
      if @sql_profile
        where_string << " OR p.Name = ?"
        where_values << @sql_profile
      end
      @caption = "<div style=\"background-color: coral;\">SQL-Profiles exists for SQL (from DBA_SQL_Profiles)</div>".html_safe
    else
      if @sql_profile
        where_string << "WHERE p.Name = ?"
        where_values << @sql_profile
        @caption << " for Name = '#{@sql_profile}'"
      end
    end

    @profiles = sql_select_all ["SELECT p.*#{", em.SGA_Usages, awr.AWR_Usages, awr.Min_History_SQL_ID" unless @single_sql}
                                 FROM   DBA_SQL_Profiles p
                                 #{"LEFT OUTER JOIN (SELECT /*+ NO_MERGE */ SQL_Profile, COUNT(*) SGA_Usages
                                                     FROM   gv$SQLArea
                                                     WHERE  SQL_profile IS NOT NULL
                                                     GROUP BY SQL_Profile
                                                    ) em ON em.SQL_Profile = p.Name
                                 #{ PackLicense.none_licensed? ? # Suppress accessing DBA_Hist_SQLStat if no management pack license
                                    "CROSS JOIN (SELECT NULL AWR_Usages, NULL Min_History_SQL_ID FROM DUAL) awr"
                                    :
                                    "LEFT OUTER JOIN (SELECT /*+ NO_MERGE */ SQL_Profile, COUNT(DISTINCT SQL_ID) AWR_Usages, MIN(SQL_ID) Min_History_SQL_ID
                                                      FROM   DBA_Hist_SQLStat
                                                      WHERE  SQL_profile IS NOT NULL
                                                      GROUP BY SQL_Profile
                                                     ) awr ON awr.SQL_Profile = p.Name"
                                 }
                                 " unless @single_sql}
                                  #{where_string}
                                 "].concat(where_values)
    render_partial
  end

  def list_sql_profile_sqltext
    @sql = sql_select_one ["SELECT SQL_Text FROM  DBA_SQL_Profiles WHERE Name = ?", params[:profile_name]]
    respond_to do |format|
      format.html {render :html => render_code_mirror(@sql) }
    end
  end

  # Existierende SQL-Plan Baselines
  def show_plan_baselines
    @force_matching_signature = prepare_param(:force_matching_signature)
    @exact_matching_signature = prepare_param(:exact_matching_signature)
    @plan_baseline_name       = prepare_param(:plan_baseline_name)

    where_string = String.new
    where_values = []

    if @force_matching_signature || @exact_matching_signature
      where_string << " WHERE b.Signature IN (?,?)"
      where_values << @force_matching_signature
      where_values << @exact_matching_signature
    else
      if @plan_baseline_name
        where_string << " AND b.Plan_Name = ?"
        where_values << @plan_baseline_name
      end
    end

    if @force_matching_signature && @exact_matching_signature &&
        sql_select_one(["SELECT COUNT(*) FROM DBA_SQL_Plan_Baselines b #{where_string}"].concat(where_values)) == 0
      @baselines = []                                                           # Suppress long running SQL if there is no result
    else
      @baselines = sql_select_all ["SELECT b.*, em.SGA_Usages, em.SQL_ID, em.Inst_ID,
                                           #{ PanoramaConnection.autonomous_database? ? "NULL" : "NVL(so.comp_data_count, 0)" }  comp_data_count
                                    FROM   DBA_SQL_Plan_Baselines b
                                    #{ "\
                                    LEFT OUTER JOIN (SELECT so.Name, so.Signature, COUNT(*) Comp_Data_Count
                                                     FROM   sys.SQLOBJ$ so
                                                     JOIN sys.sqlobj$data sod ON   sod.signature = so.signature
                                                                              AND  sod.category  = so.category
                                                                              AND  sod.obj_type  = so.obj_type
                                                                              AND  sod.plan_id   = so.plan_id
                                                      WHERE so.Obj_Type = 2 /* SQL plan baseline */
                                                      GROUP BY so.Name, so.Signature
                                                    ) so ON so.Name = b.Plan_Name AND so.Signature = b.Signature
                                      " unless PanoramaConnection.autonomous_database?
                                    }
                                    LEFT OUTER JOIN   (SELECT /*+ NO_MERGE */ SQL_Plan_Baseline, COUNT(*) SGA_Usages,
                                                              MIN(SQL_ID) SQL_ID,
                                                              MIN(Inst_ID) KEEP (DENSE_RANK FIRST ORDER BY SQL_ID) Inst_ID /* Inst_ID according to MIN(SQL_ID) */
                                                       FROM   gv$SQLArea
                                                       WHERE  SQL_Plan_Baseline IS NOT NULL
                                                       GROUP BY SQL_Plan_Baseline
                                                      ) em ON em.SQL_Plan_Baseline = b.Plan_Name
                                    #{where_string}
                                     "].concat(where_values)
    end
    render_partial
  end

  def list_plan_baseline_hints
    @plan_name = params[:plan_name]
    @signature = params[:signature]

    @baseline_hints = sql_select_all ["SELECT sod.comp_data
                                       FROM   sys.SQLOBJ$ so
                                       JOIN   sys.sqlobj$data sod ON  sod.signature = so.signature
                                                                  AND  sod.category  = so.category
                                                                  AND  sod.obj_type  = so.obj_type
                                                                  AND  sod.plan_id   = so.plan_id
                                       WHERE  so.Name = ? AND so.Signature = ? AND so.Obj_Type = 2 /* SQL plan baseline */
                                     ", @plan_name, @signature]
    render_partial
  end

  def list_plan_baseline_dbms_xplan
    @sql_handle = prepare_param :sql_handle
    @plan_name  = prepare_param :plan_name

    baselines = sql_select_all ["SELECT Plan_Table_Output FROM TABLE(DBMS_XPLAN.display_sql_plan_baseline(?, ?, format=>'ADVANCED'))", @sql_handle, @plan_name]
    @baseline = String.new
    baselines.each do |b|
      @baseline << my_html_escape(b.plan_table_output)
      @baseline << "<br/>"
    end

    render_partial
    #respond_to do |format|
    #      format.html {render :html => "<pre class='yellow-panel' style='white-space: pre-wrap;'>#{baseline}</pre>".html_safe }
    #end
  end

  def list_sql_plan_baseline_sqltext
    @sql = sql_select_one ["SELECT SQL_Text FROM  DBA_SQL_Plan_Baselines WHERE Plan_Name = ?", params[:plan_name]]
    respond_to do |format|
      format.html {render :html => render_code_mirror(@sql) }
    end

  end


  # Existierende stored outlines
  def show_stored_outlines
    @force_matching_signature = prepare_param(:force_matching_signature)
    @exact_matching_signature = prepare_param(:exact_matching_signature)

    where_string = String.new
    where_values = []
    @caption = "Stored outlines from DBA_Outlines"
    @single_sql = false

    if @force_matching_signature && @exact_matching_signature
      where_string << "WHERE  Signature = sys.UTL_RAW.Cast_From_Number(TO_NUMBER(?)) OR     Signature = sys.UTL_RAW.Cast_From_Number(TO_NUMBER(?))"
      where_values << @exact_matching_signature.to_s                            # dont show real numeriv value, not xEy
      where_values << @force_matching_signature.to_s                            # dont show real numeriv value, not xEy

      @caption = "<div style=\"background-color: coral;\">Stored outlines exists for SQL (from DBA_Outlines)</div>".html_safe
      @single_sql = true
    end

    @outlines = sql_select_all ["SELECT *
                                 FROM   DBA_Outlines
                                 #{where_string}"].concat(where_values)

    render_partial
  end

  def show_sql_translations
    @translated_sql_id = prepare_param :translated_sql_id                             # optional filter condition

    where_string = String.new
    where_values = []

    if @translated_sql_id
      where_string << "WHERE t.SQL_ID = ? OR "
      where_values << @translated_sql_id
      if 0 < sql_select_one(["SELECT COUNT(*) FROM gv$SQLArea WHERE SQL_ID = ? AND RowNum < 2", @translated_sql_id])
        where_string << "DBMS_LOB.COMPARE(t.Translated_Text, (SELECT SQL_FullText FROM gv$SQLArea WHERE SQL_ID = ? AND RowNum < 2)) = 0"
        where_values << @translated_sql_id
      else
        if 0 < sql_select_one(["SELECT COUNT(*) FROM DBA_Hist_SQLText WHERE DBID = ? AND SQL_ID = ? AND RowNum < 2", get_dbid, @translated_sql_id])
          where_string << "DBMS_LOB.COMPARE(t.Translated_Text, (SELECT SQL_Text FROM DBA_Hist_SQLText WHERE DBID = ? AND SQL_ID = ? AND RowNum < 2)) = 0"
          where_values << get_dbid
          where_values << @translated_sql_id
        else
          where_string = "WHERE 1=2"    # without hit
          where_values = []
          Rails.logger.error('DbaSgaController.show_sql_translations') { "No SQL text found in gv$SQLArea or DBA_Hist_SQLText for SQL-ID='#{@translated_sql_id}'" }
        end
      end
    end

    @translations = sql_select_all ["SELECT t.Owner, t.Profile_Name, SUBSTR(t.SQL_Text, 1,20) SQL_Text, t.SQL_ID, SUBSTR(t.translated_Text, 1,20) Translated_Text, t.Enabled
                                            #{", t.Registration_Time, t.Client_Info, t.Module, t.Action, uu.UserName Parsing_User_Name, us.UserName Parsing_Schema_Name, t.Comments" if get_db_version > '12.1.0.1.0' }
                                            #{", t.Error_Code, t.Error_Source, t.Translation_Method, t.Dictionary_SQL_ID " if get_db_version >= '12.2'}
                                     FROM   DBA_SQL_Translations t
                                     #{"LEFT OUTER JOIN All_Users uu ON uu.User_ID = t.Parsing_User_ID
                                        LEFT OUTER JOIN All_Users us ON uu.User_ID = t.Parsing_Schema_ID" if get_db_version > '12.1.0.1.0' }
                                     #{where_string}
                                    "].concat(where_values)
    render_partial
  end

  def list_sql_translation_sql_text
    @sql_text = sql_select_one ["SELECT SQL_Text FROM DBA_SQL_Translations WHERE Owner = ? AND Profile_Name = ? AND SQL_ID = ?", params[:owner], params[:profile_name], params[:sql_id]]
    respond_to do |format|
      format.html {render :html => render_code_mirror(@sql_text) }
    end
  end

  def list_sql_translation_translated_text
    @sql_text = sql_select_one ["SELECT Translated_Text FROM DBA_SQL_Translations WHERE Owner = ? AND Profile_Name = ? AND SQL_ID = ?", params[:owner], params[:profile_name], params[:sql_id]]
    respond_to do |format|
      format.html {render :html => render_code_mirror(@sql_text) }
    end
  end

  def generate_drop_sql_translation_sql
    owner                    = prepare_param :owner
    sql_translation_profile  = prepare_param :sql_translation_profile
    org_sql_id               = prepare_param :org_sql_id

    translations_in_profile = sql_select_one ["SELECT COUNT(*) FROM DBA_SQL_Translations WHERE Owner = ? AND Profile_Name = ?", owner, sql_translation_profile]
    org_sql_text = sql_select_one ["SELECT SQL_Text FROM DBA_SQL_Translations WHERE Owner = ? AND Profile_Name = ? AND SQL_ID = ?", owner, sql_translation_profile, org_sql_id]

    raise  PopupMessageException.new "No SQL translation found for owner '#{owner}' and profile '#{sql_translation_profile}' and SQL ID '#{org_sql_id}'" if org_sql_text.nil?
    @code = "\
-- Execute as user '#{owner}' to drop this SQL translation
BEGIN
  DBMS_SQL_TRANSLATOR.DEREGISTER_SQL_TRANSLATION(profile_name => '#{sql_translation_profile}',
                                                  sql_text    => '#{org_sql_text.gsub("'", "''")}'
  );
END;
/

"
    if translations_in_profile > 1
      @code << "\
-- Execute as user '#{owner}' to drop this SQL translation profile
-- But be aware that there are still #{translations_in_profile-1 } other translations in that profile
-- EXEC DBMS_SQL_TRANSLATOR.DROP_PROFILE('#{sql_translation_profile}');
"
    else
      @code << "\
-- Execute as user #{owner} to drop this SQL translation profile
-- The current translation was the only one in this profile
EXEC DBMS_SQL_TRANSLATOR.DROP_PROFILE('#{sql_translation_profile}');
"
    end

    @caption = "Code for drop of SQL Translation and SQL Translation Profile"
    render_partial :show_generated_code
  end

  def show_sql_patches
    @exact_signature = prepare_param :exact_signature
    @force_signature = prepare_param :force_signature
    @sql_patch_name  = prepare_param :sql_patch_name

    where_stmt = String.new
    where_values = []

    if @exact_signature && @force_signature
      where_stmt = "WHERE (p.Force_Matching = 'YES' AND p.Signature = ?) OR (p.Force_Matching = 'NO' AND p.Signature = ?)"
      where_values << @force_signature
      where_values << @exact_signature
    else
      if @sql_patch_name
        where_stmt = "WHERE p.Name = ?"
        where_values << @sql_patch_name
      end
    end

    begin
      sql_column_list = "s.Min_Inst_ID, NVL(s.Instance_Count, 0) Instance_Count, s.Min_SQL_ID, NVL(s.SQL_ID_Count, 0) SQL_ID_Count"
      sql_join        = "LEFT OUTER JOIN (SELECT /*+ NO_MERGE */          SQL_Patch,
                                                 MIN(Inst_ID)             Min_Inst_ID,
                                                 COUNT(DISTINCT Inst_ID)  Instance_Count,
                                                 MIN(SQL_ID)              Min_SQL_ID,
                                                 COUNT(DISTINCT SQL_ID)   SQL_ID_Count
                                          FROM   gv$SQL
                                          WHERE  SQL_Patch IS NOT NULL
                                          GROUP BY SQL_Patch
                                         ) s ON s.SQL_Patch = p.Name"

      @sql_patches = sql_select_all ["SELECT p.*, TO_CHAR(p.Signature) Char_Signature, sod.comp_data, #{sql_column_list}
                                      FROM DBA_SQL_Patches p
                                      #{sql_join}
                                      JOIN sys.sqlobj$ so ON so.Name = p.Name AND so.Signature = p.Signature AND so.Category = p.Category AND so.Obj_Type = 3 /* SQL patch */
                                      JOIN sys.sqlobj$data sod ON sod.signature = so.signature
                                                      and     sod.category = so.category
                                                      and     sod.obj_type = so.obj_type
                                                      and     sod.plan_id = so.plan_id
                                      #{where_stmt}"].concat(where_values)
    rescue Exception                                                            # workaround for autonomous cloud service without access on sys-tables
      @sql_patches = sql_select_all ["SELECT p.*, TO_CHAR(p.Signature) Char_Signature, 'No access allowed on sys.sqlobj$ and sys.sqlobj$data !' comp_data, #{sql_column_list}
                                      FROM DBA_SQL_Patches p
                                      #{sql_join}
                                      #{where_stmt}"].concat(where_values)
    end
    render_partial
  end

  def list_sql_patch_sql_text
    @sql_text = sql_select_one ["SELECT SQL_Text FROM DBA_SQL_Patches WHERE Category = ? AND TO_CHAR(Signature) = ?", params[:category], params[:signature]]
    respond_to do |format|
      format.html {render :html => render_code_mirror(@sql_text) }
    end
  end

  def list_sql_tuning_advisor_tasks
    @tasks = sql_select_iterator "SELECT t.*, o.SQL_Count, o.SQL_ID
                                  FROM   DBA_Advisor_Tasks t
                                  LEFT OUTER JOIN  (SELECT /*+ NO_MERGE */ Task_ID, COUNT(*) SQL_Count, MIN(#{ get_db_version >= '19' ? "Adv_SQL_ID" : "NULL"}) SQL_ID
                                                    FROM   DBA_Advisor_Objects
                                                    WHERE  #{ get_db_version >= '19' ? "Adv_SQL_ID" : "NULL"} IS NOT NULL
                                                    GROUP BY Task_ID
                                                   ) o ON o.Task_ID = t.Task_ID
                                  WHERE t.Advisor_Name = 'SQL Tuning Advisor'
                                  ORDER BY t.Created DESC
                                 "
    render_partial
  end

  def sql_tuning_advisor_task_report
    owner =     prepare_param :owner
    task_name = prepare_param :task_name
    @report = sql_select_one ["SELECT DBMS_SQLTUNE.report_tuning_task(/* Task Name */ ?, /* Type*/ 'TEXT', /* Level */ 'ALL', owner_name => ? )
                               FROM DUAL", task_name, owner]
    render_partial
  end

  def sql_tuning_advisor_task_sqls
    @task_id = prepare_param_int :task_id
    @sqls = sql_select_iterator ["SELECT Adv_SQL_ID SQL_ID,  Attr4 SQL_Text
                                  FROM   DBA_Advisor_Objects
                                  WHERE  Task_ID = ?
                                  AND    Adv_SQL_ID IS NOT NULL
                                 ", @task_id]
    render_partial
  end

  def list_dbms_xplan_display
    instance        = params[:instance]
    sql_id          = params[:sql_id]
    child_number    = params[:child_number]
    child_address   = params[:child_address]

    @plans = sql_select_all ["
      SELECT * FROM TABLE(DBMS_XPLAN.DISPLAY(
                            'gv$sql_plan_statistics_all',
                            NULL,
                            'ADVANCED ALLSTATS LAST',
                            'inst_id = #{instance} AND sql_id = ''#{sql_id}'' AND child_number = #{child_number} AND Child_Address=HEXTORAW(''#{child_address}'')'
                          ))"]
    render_partial
  end

  # Show the children combined with a statusbar message
  # Needs params:
  # - :update_area, :instance, :sql_id, :object_status, :con_id
  def list_dbms_xplan_display_multiple_children
    add_statusbar_message("Please select one of the multiple child cursors and click DBMS_XPLAN again")
    list_sql_child_cursors
  end

  # Show possibilities to influence the sql plan
  def influence_sql_plan
    @sql_id                     = prepare_param :sql_id
    @user_name                  = prepare_param :user_name
    @min_snap_id                = prepare_param :min_snap_id                    # only set if called from DBA_Hist_SQLStat view
    @max_snap_id                = prepare_param :max_snap_id                    # only set if called from DBA_Hist_SQLStat view
    @dbid                       = prepare_param_dbid                            # only set if called from DBA_Hist_SQLStat view
    @force_matching_signature   = prepare_param :force_matching_signature
    @exact_matching_signature   = prepare_param :exact_matching_signature
    @plan_hash_value            = prepare_param :plan_hash_value                # only set if called from SGA view with unique plan hash value

    render_partial
  end

  def report_sql
    @sql_id                     = prepare_param :sql_id
    result = PanoramaConnection.exec_clob_plsql_function("DBMS_SQLDIAG.Report_SQL(SQL_ID => ?, Level => 'ALL')", [@sql_id])
    result.sub!(/<head>/, "<head><title>SQL Diagnostic Report for SQL-ID #{@sql_id}</title>")
    respond_to do |format|
      format.html {render plain: result }
    end

  end

  def show_sql_tuning_advisor
    @sql_id       = prepare_param :sql_id
    @min_snap_id  = prepare_param :min_snap_id                                  # only set if called from DBA_Hist_SQLStat view
    @max_snap_id  = prepare_param :max_snap_id                                  # only set if called from DBA_Hist_SQLStat view
    @dbid         = prepare_param_dbid                                                    # only set if called from DBA_Hist_SQLStat view
    @name   = "Panorama_#{@sql_id}"
    render_partial
  end

  def run_sql_tuning_advisor
    @sql_id             = prepare_param :sql_id
    @min_snap_id        = prepare_param :min_snap_id                            # only set if called from DBA_Hist_SQLStat view
    @max_snap_id        = prepare_param :max_snap_id                            # only set if called from DBA_Hist_SQLStat view
    @dbid               = prepare_param_dbid                                              # only set if called from DBA_Hist_SQLStat view
    name                = prepare_param :name
    description         = prepare_param(:description) || ''
    time_limit          = prepare_param_int :time_limit
    overwrite_existing  = prepare_param_boolean :overwrite_existing
    scope               = prepare_param :scope

    if overwrite_existing
      if sql_select_one(["SELECT COUNT(*) FROM DBA_Advisor_Tasks WHERE Owner = USER AND Task_Name = ?", name]) > 0
        PanoramaConnection.sql_execute ["CALL DBMS_SQLTUNE.drop_tuning_task(?)", name]
      end
    end

    @task_name = if @min_snap_id && @max_snap_id                                # only set if called from DBA_Hist_SQLStat view
                   sql_select_one ["\
                    SELECT DBMS_SQLTUNE.create_tuning_task(
                      begin_snap  => ?,
                      end_snap    => ?,
                      sql_id      => ?,
                      scope       => ?,
                      time_limit  => ?,
                      task_name   => ?,
                      description => ?,
                      dbid        => ?
                    ) FROM DUAL", @min_snap_id, @max_snap_id, @sql_id, scope, time_limit, name, description, @dbid]
                 else                                                           # called from SGA view
                   sql_select_one ["\
                    SELECT DBMS_SQLTUNE.create_tuning_task(
                      sql_id      => ?,
                      scope       => ?,
                      time_limit  => ?,
                      task_name   => ?,
                      description => ?
                    ) FROM DUAL", @sql_id, scope, time_limit, name, description]
                 end

    PanoramaConnection.sql_execute ["CALL DBMS_SQLTUNE.execute_tuning_task(?)", @task_name]

    @report = sql_select_one ["SELECT DBMS_SQLTUNE.report_tuning_task(/* Task Name */ ?, /* Type*/ 'TEXT', /* Level */ 'ALL', owner_name => USER ) FROM DUAL", @task_name]

    @profile_recommendation_created = sql_select_one(["SELECT COUNT(*) FROM DBA_Advisor_Recommendations WHERE Owner = USER AND Task_Name = ? AND Type = 'SQL PROFILE'", @task_name]) > 0

    render_partial
  end

  # generate a script comparable to the activity from above run_sql_tuning_advisor
  def generate_sql_tuning_advisor
    sql_id             = prepare_param :sql_id
    min_snap_id        = prepare_param :min_snap_id                            # only set if called from DBA_Hist_SQLStat view
    max_snap_id        = prepare_param :max_snap_id                            # only set if called from DBA_Hist_SQLStat view
    dbid               = prepare_param_dbid                                              # only set if called from DBA_Hist_SQLStat view

    task_name = "Panorama_#{sql_id}"
    result = "
-- Run SQL Tuning Advisor SQL-ID = '#{sql_id}'
-- Generated with Panorama at #{Time.now}

SET SERVEROUTPUT ON;

DECLARE
  Task_Name VARCHAR2(200);
BEGIN
"
    if @min_snap_id && @max_snap_id                                # only set if called from DBA_Hist_SQLStat view
      result << "\
  Task_Name := DBMS_SQLTUNE.create_tuning_task(
                              begin_snap  => #{min_snap_id},
                              end_snap    => #{max_snap_id},
                              sql_id      => '#{sql_id}',
                              scope       => 'COMPREHENSIVE',
                              time_limit  => 60, /* adjust to your needs */
                              task_name   => '#{task_name}',
                              description => '<my description of task>',
                              dbid        => #{dbid}
                            );
      "
    else
      result << "\
  Task_Name := DBMS_SQLTUNE.create_tuning_task(
                              sql_id      => '#{sql_id}',
                              scope       => 'COMPREHENSIVE',
                              time_limit  => 60, /* adjust to your needs */
                              task_name   => '#{task_name}',
                              description => '<my description of task>'
                            );
      "
    end

    result << "
  DBMS_SQLTUNE.execute_tuning_task(Task_Name);
  DBMS_OUTPUT.PUT_LINE(DBMS_SQLTUNE.report_tuning_task(Task_Name, /* Type*/ 'TEXT', /* Level */ 'ALL', owner_name => USER ));
END;
/

-- to accept a SQL profile provided by this SQL Advisor tuning task execute:
-- EXEC DBMS_SQLTUNE.accept_sql_profile(task_name => '#{task_name}', name => '#{task_name}', task_owner => USER, replace => TRUE);

-- to drop the SQL Advisor tuning task as last step execute:
-- EXEC DBMS_SQLTUNE.drop_tuning_task('#{task_name}');
"
    respond_to do |format|
      format.html {render :html => render_code_mirror(result) }
    end
  end

  def generate_sql_plan_baseline_from_sga
    sql_id                      = prepare_param :sql_id
    plan_hash_value             = prepare_param :plan_hash_value
    force_matching_signature    = prepare_param :force_matching_signature
    exact_matching_signature    = prepare_param :exact_matching_signature

    result = "
-- Build SQL plan baseline for SQL-ID = '#{sql_id}', plan hash value = #{plan_hash_value}
-- Generated with Panorama at #{Time.now}
-- Should be executed as user with DBA privileges

SET SERVEROUTPUT ON;

DECLARE
  cur           sys_refcursor;
  hit_count     PLS_INTEGER;
  sql_handle    VARCHAR2(30);
  plan_name     VARCHAR2(30);
BEGIN
  hit_count := DBMS_SPM.LOAD_PLANS_FROM_CURSOR_CACHE (
    sql_id           => '#{sql_id}',
    plan_hash_value  => #{plan_hash_value},
    fixed            => 'YES',
    enabled          => 'YES'
  );

  -- Get access criteria for the new created baseline based on exact- or force-signature
  SELECT SQL_Handle, Plan_Name INTO sql_handle, plan_name FROM DBA_SQL_Plan_Baselines
  WHERE  (Signature = #{force_matching_signature} OR Signature = #{exact_matching_signature})
  AND    Created > SYSDATE-0.1;

  -- Set the description according to your choice (max. 500 chars)
  hit_count := DBMS_SPM.ALTER_SQL_PLAN_BASELINE(SQL_Handle => sql_handle, Plan_Name => plan_name, Attribute_Name => 'description', Attribute_Value => 'Baseline generated by Panorama ...');

  -- You can check the existence of the baseline now by executing:
  -- SELECT * FROM dba_sql_plan_baselines;
  -- or by looking at SQL details page for your SQL with Panorama

  -- Next commands remove currently existing cursors of this SQL from SGA to ensure hard parse with SQL plan baseline at next execution
"

    if PanoramaConnection.rac?
      result << "  -- Because your system uses RAC you should execute the following block with DBMS_SHARED_POOL.PURGE once again connected on the appropriate RAC-instance\n"
      instances = sql_select_all(["SELECT Inst_ID FROM gv$SQLArea WHERE SQL_ID=?", sql_id])
      result << "  -- at generation time of this script the SQL is loaded in SGA at this RAC instances: #{instances.map{|i| i.inst_id }.join(', ')}\n"
    end

    result << "
  FOR cu IN (SELECT RAWTOHEX(Address) Address, Hash_Value FROM v$SQLArea WHERE SQL_ID='#{sql_id}') LOOP
    DBMS_SHARED_POOL.PURGE (cu.address||', '||cu.hash_value, 'C');
    DBMS_OUTPUT.PUT_LINE('Existing cursor for SQL-ID=#{sql_id} removed from SGA');
  END LOOP;
END;
/

-- ######### to remove an existing SQL plan baseline execute the following:
-- Get the SQL-Handle of your baseline from Panorama's selections or by
-- SELECT * FROM dba_sql_plan_baselines WHERE SQL_Text LIKE '%<your SQL>%';

-- Drop all baselines of the SQL with the given SQL-Handle
-- DECLARE
--   v_dropped_plans number;
-- BEGIN
--   v_dropped_plans := DBMS_SPM.DROP_SQL_PLAN_BASELINE (sql_handle => 'SQL_b6b0d1c71cd1807b');
--   DBMS_OUTPUT.PUT_LINE('dropped ' || v_dropped_plans || ' plans');
-- END;
-- /

"

    respond_to do |format|
      format.html {render :html => render_code_mirror(result) }
    end

  end

  def generate_drop_sql_plan_baseline_sql
    sql_handle  = prepare_param :sql_handle
    plan_name   = prepare_param :plan_name

    @code = "
-- Drop the baseline of the SQL with the given SQL-handle and name
SET SERVEROUTPUT ON;
DECLARE
  v_dropped_plans number;
BEGIN
  v_dropped_plans := DBMS_SPM.DROP_SQL_PLAN_BASELINE (sql_handle => '#{sql_handle}', plan_name => '#{plan_name}');
  DBMS_OUTPUT.PUT_LINE('dropped ' || v_dropped_plans || ' plan baseline');
END;
/
"
    @caption = "Code for drop of a SQL Plan Baseline"
    render_partial :show_generated_code
  end

  def generate_drop_all_sql_plan_baselines_sql
    sql_handle  = prepare_param :sql_handle

    @code = "
-- Drop all baselines of the SQL with the given SQL-handle
SET SERVEROUTPUT ON;
DECLARE
  v_dropped_plans number;
BEGIN
  v_dropped_plans := DBMS_SPM.DROP_SQL_PLAN_BASELINE (sql_handle => '#{sql_handle}');
  DBMS_OUTPUT.PUT_LINE('dropped ' || v_dropped_plans || ' plan baselines');
END;
/
"
    @caption = "Code for drop of all SQL Plan Baselines of a SQL"
    render_partial :show_generated_code
  end

  def generate_change_sql_plan_baseline_sql
    sql_handle  = prepare_param :sql_handle
    plan_name   = prepare_param :plan_name

    @code = "
/* Change attributes of the baseline of the SQL with the given SQL-handle and name
Possible attribtes are:
ENABLED:	    'YES' / 'NO'	YES means the optimizer considers the plan, NO means it ignores it. The plan is only used if it is also ACCEPTED.
FIXED:	      'YES' / 'NO'	A fixed plan takes precedence over non-fixed plans. Once a statement has a fixed plan, no new plans are captured for it as unaccepted candidates.
AUTOPURGE:	  'YES' / 'NO'	YES means the plan is purged automatically once it has gone unused for longer than the retention period. You set that period with DBMS_SPM.configure('PLAN_RETENTION_WEEKS', …), and the default is 53 weeks. NO keeps the plan permanently.
PLAN_NAME:	  new name, max. 30 characters	Renames the plan.
DESCRIPTION:	text, max. 500 bytes	Sets a free-text description.
*/

SET SERVEROUTPUT ON;
DECLARE
  n PLS_INTEGER;
BEGIN
  n := DBMS_SPM.alter_sql_plan_baseline(
         sql_handle      => '#{sql_handle}',
         plan_name       => '#{plan_name}',
         attribute_name  => 'ENABLED',
         attribute_value => 'NO');
  DBMS_OUTPUT.put_line(n || ' Plan baselines changed');
END;
/
"
    @caption = "Code for change of SQL Plan Baseline"
    render_partial :show_generated_code
  end

  def create_profile_from_sql_tuning_advisor_task
    @sql_id     = prepare_param :sql_id
    @task_name  = prepare_param :task_name
    PanoramaConnection.sql_execute ["CALL DBMS_SQLTUNE.accept_sql_profile(task_name => ?, name => ?, task_owner => USER, replace => TRUE)", @task_name, @task_name]
    show_popup_message("SQL Profile '#{@task_name}' created for SQL ID = '#{@sql_id}' based on Tuning Advisor task recommendation.")
  end

  def drop_sql_tuning_advisor_task
    @task_name = prepare_param :task_name
    PanoramaConnection.sql_execute ["CALL DBMS_SQLTUNE.drop_tuning_task(?)", @task_name]
    show_popup_message("SQL Tuning Advisor task '#{@task_name}' dropped.")
  end

  def generate_drop_sql_profile_sql
    sql_profile  = prepare_param :sql_profile

    @code = "EXEC DBMS_SQLTUNE.Drop_SQL_Profile('#{sql_profile}');"
    @caption = "Code for drop of SQL Profile"
    render_partial :show_generated_code
  end

  def generate_sql_translation
    @sql_id              = params[:sql_id]
    user_name            = params[:user_name]

    if params[:fixed_user].nil? || params[:fixed_user] == ''
      user_where_values = [@sql_id, @sql_id]
      user_sql =  "SELECT u.UserName
                   FROM   (SELECT DISTINCT User_ID
                           FROM   gv$Active_Session_History
                           WHERE  SQL_ID = ?
                          ) a
                   JOIN   All_Users u ON u.User_ID = a.User_ID
                   UNION
                   SELECT Parsing_schema_Name
                   FROM   gv$SQLArea
                   WHERE  SQL_ID = ?
                  "
      unless PackLicense.none_licensed?
        user_where_values << @sql_id
        user_sql << "UNION
                     SELECT Parsing_Schema_Name
                     FROM   DBA_Hist_SQLStat
                     WHERE  SQL_ID = ?
                    "
      end

      @user_data = sql_select_all [user_sql].concat(user_where_values)

      user_name = @user_data[0].username if @user_data.count == 1                 # Switch username to the real session owner
      if @user_data.count > 1
        render_partial :select_user_for_generate_sql_translation
        return
      end
    end

    db_trigger_name     = "Panorama_Transl_#{user_name}"[0, 30]
    profile_name        = "Panorama_Transl_#{user_name}".upcase[0, 30]

    sql_text = sql_select_one ["SELECT SQL_FullText FROM gv$SQLArea WHERE SQL_ID = ?", @sql_id]
    sql_text = sql_select_one ["SELECT SQL_Text FROM DBA_Hist_SQLText WHERE DBID = ? AND SQL_ID = ?", get_dbid, @sql_id] if sql_text.nil? && !PackLicense.none_licensed?

    profile_exists = 0 < sql_select_one(["SELECT COUNT(*) FROM DBA_SQL_Translations WHERE Owner = ? AND Profile_Name = ? ", user_name, profile_name])

    result = "
-- Script for establishing SQL translation for SQL-ID='#{@sql_id}' based on SQL translation framework ( https://docs.oracle.com/database/121/DRDAA/sql_transl_arch.htm#DRDAA131 )
-- Generated by Panorama at #{Time.now}
-- Executing this script allows you to change the complete syntax of this SQL. Only result structure and used bind variables must remain consistent.
-- This allows you to transparently fix each problem caused by the semantic of this SQL without any change of the calling application.
-- Existing translations for the resulting SQLs are shown by Panorama in SQL-details view.
-- All existing translations are listed in Panorama via menu 'SGA/PGA-details' / 'SQL plan management' / 'SQL translations'

-- Attributes that must be adjusted by you in this script:
--   - Name of the user that is really executing the SQL if this is different from current chosen user '#{user_name}'
--   - Translated SQL text, currently initialized with the text of the original SQL

-- To activate the translation you must reconnect your session to make the LOGON-trigger working (restart application or reset session pool)

-- ############# Following activities should be sequentially executed in this order to establish translation #############

-- 1. ####### Execute as DBA to establish translation:

GRANT CREATE SQL TRANSLATION PROFILE TO #{user_name};

GRANT ALTER SESSION TO #{user_name};


-- 2. ####### Execute as user #{user_name} to establish translation:

#{ "-- Following sequence for profile creation commented out because profile already exists for user #{user_name}
-- " if profile_exists}EXEC DBMS_SQL_TRANSLATOR.CREATE_PROFILE('#{profile_name}');

BEGIN
DBMS_SQL_TRANSLATOR.REGISTER_SQL_TRANSLATION('#{profile_name}',
'#{sql_escape(sql_text)}',
-- ####### Adjust the following SQL text as translation target on your needs
'#{sql_escape(sql_text)}',
TRUE);
END;
/


-- 3. ####### Execute as SYS as SYSDBA to establish translation:
-- If not created as SYS you'll get \"ORA-01031: insufficient privileges\" at execution of \"ALTER SESSION SET SQL_TRANSLATION_PROFILE\"
-- Check alert log for errors from logon trigger if translation does not work in new session

CREATE TRIGGER #{db_trigger_name} AFTER LOGON ON DATABASE
BEGIN
  -- created by SQL translation script generated by Panorama to allow translation of SQL with SQL-ID='#{@sql_id}'
  IF USER = '#{user_name}' THEN
    EXECUTE IMMEDIATE 'ALTER SESSION SET CURRENT_SCHEMA=#{user_name}';
    EXECUTE IMMEDIATE 'ALTER SESSION SET SQL_TRANSLATION_PROFILE=#{profile_name}';
    EXECUTE IMMEDIATE 'ALTER SESSION SET EVENTS =''10601 trace name context forever, level 32''';
  END IF;
END;
/

-- ############# Following activities should be sequentially executed in this order to remove translation if not needed anymore #############

-- 1. ####### Execute as SYS to remove translation if not needed anymore:

DROP TRIGGER #{db_trigger_name};

-- 2. ####### Execute as user #{user_name} to remove translation if not needed anymore:

BEGIN
DBMS_SQL_TRANSLATOR.DEREGISTER_SQL_TRANSLATION('#{profile_name}',
'#{sql_escape(sql_text)}'
);
END;
/

-- Drop profile only if no more translations are registered to the profile (see DBA_SQL_Translations)
--EXEC DBMS_SQL_TRANSLATOR.DROP_PROFILE('#{profile_name}');


-- ############ Remarks:
-- To activate the translation you must usually reconnect your session to make the LOGON-trigger working.
-- There is a solution to set the needed event in an already running session like:
-- EXEC DBMS_SYSTEM.set_ev(<sid>, <serial#>, 10601, 32, '');
-- but I did not found a solution for setting SQL_TRANSLATION_PROFILE=#{profile_name} in a running session


"

    respond_to do |format|
      format.html {render :html => render_code_mirror(result) }
    end
  end

  def generate_sql_profile
    @sql_id              = params[:sql_id]

    profile_name     = "Panorama-Profile #{@sql_id}"

    sql_text = sql_select_one ["SELECT SQL_FullText FROM gv$SQLStats WHERE SQL_ID = ?", @sql_id]
    if sql_text.nil?
      if PackLicense.none_licensed?
        raise "No SQL text found for SQL-ID='#{@sql_id}' in gv$SQLArea"
      else
        sql_text = sql_select_one ["SELECT SQL_Text FROM DBA_Hist_SQLText WHERE DBID = ? AND SQL_ID = ?", get_dbid, @sql_id]
        raise "No SQL text found for SQL-ID='#{@sql_id}' in gv$SQLArea or DBA_Hist_SQLText" if sql_text.nil?
      end
    end

    existing_profile_for_sql = sql_select_one ["SELECT Name
                                              FROM   DBA_SQL_Profiles p
                                              CROSS JOIN (SELECT /*+ NO_MERGE */ SQL_Text, SQL_Profile
                                                          FROM   (
                                                                  SELECT SQL_Fulltext SQL_Text, SQL_Profile FROM gv$SQL WHERE SQL_ID = ?
                                                                  #{"UNION ALL
                                                                  SELECT SQL_Text, NULL SQL_Profile FROM DBA_Hist_SQLText WHERE DBID = ? AND SQL_ID = ?" if !PackLicense.none_licensed?
    }
                                                                 )
                                                          WHERE  RowNum < 2
                                                         ) s
                                              WHERE  (   DBMS_LOB.Compare(p.SQL_Text, s.SQL_Text) = 0
                                                      OR s.SQL_Profile = p.Name
                                                     )
                                             ", @sql_id].concat(!PackLicense.none_licensed? ? [get_dbid, @sql_id] : [])

    result = "
-- Script for establishing SQL profile for SQL-ID='#{@sql_id}'
-- Generated by Panorama at #{Time.now}
-- Executing this script allows you to add optimizer hints that are used for execution of this SQL.
-- This allows you to transparently influence execution plan without any change of the calling application.
-- Existing SQL-profiles for SQLs are shown by Panorama in SQL-details view.
-- All existing SQL-profiles are listed in Panorama via menu 'SGA/PGA-details' / 'SQL plan management' / 'SQL profiles'

-- Attributes that must be adjusted by you in this script for parameters:
--   - 'hint_text'   Place your optimizer hints here.
--                   Be aware that query block names and table-aliases must be used in optimizer hints
--                   with the final query block name (with hash) from QBLOCK_NAME and the table name + original query block name from OBJECT_ALIAS of v$SQL_PLAN!
--                   Panorama shows query block name and alias in execution plan view by mouse over hint on column \"Object name\"
--                    or as additional columns \"Query block name\" and \"Object alias\".
--                   Example: \"FULL(@SEL$E029B2FF tab@SEL$2)\" where \"tab\" ist the table alias used in SQL-statement
--   - 'decription'  describe purpose of SQL profile

-- ############# To establish SQL profile execute this as SYSDBA #############
-- on Pluggable database execute it connected to PDB, not CDB

#{ "-- Drop already existing SQL profile for this SQL before applying new patch
EXEC DBMS_SQLTUNE.Drop_SQL_Profile('#{existing_profile_for_sql}');
" if !existing_profile_for_sql.nil?}

BEGIN
  DBMS_SQLTUNE.Import_SQL_Profile(
    sql_text    => '#{sql_escape(sql_text)}',
    name        => '#{profile_name}',
    profile     => SQLPROF_ATTR('< my personal hint>'),
    description => 'My personal description for profile',
    force_match => TRUE
  );
END;
/

-- ############# To remove the SQL-profile if not needed anymore execute this as SYSDBA #############
-- EXEC DBMS_SQLTUNE.Drop_SQL_Profile('#{existing_profile_for_sql}');
"

    respond_to do |format|
      format.html {render :html => render_code_mirror(result) }
    end
  end


  def generate_sql_patch
    @sql_id              = params[:sql_id]

    patch_name     = "Panorama-Patch #{@sql_id}"

    sql_text = sql_select_one ["SELECT SQL_FullText FROM gv$SQLStats WHERE SQL_ID = ?", @sql_id]
    if sql_text.nil?
      if PackLicense.none_licensed?
        raise "No SQL text found for SQL-ID='#{@sql_id}' in gv$SQLArea"
      else
        sql_text = sql_select_one ["SELECT SQL_Text FROM DBA_Hist_SQLText WHERE DBID = ? AND SQL_ID = ?", get_dbid, @sql_id]
        raise "No SQL text found for SQL-ID='#{@sql_id}' in gv$SQLArea or DBA_Hist_SQLText" if sql_text.nil?
      end
    end

    existing_patch_for_sql = sql_select_one ["SELECT Name
                                              FROM   DBA_SQL_Patches p
                                              CROSS JOIN (SELECT /*+ NO_MERGE */ SQL_Text, SQL_Patch
                                                          FROM   (
                                                                  SELECT SQL_FullText SQL_Text, SQL_Patch FROM gv$SQL WHERE SQL_ID = ?
                                                                  #{"UNION ALL
                                                                  SELECT SQL_Text, NULL SQL_Patch FROM DBA_Hist_SQLText WHERE DBID = ? AND SQL_ID = ?" if !PackLicense.none_licensed?
                                                                  }
                                                                 )
                                                          WHERE  RowNum < 2
                                                         ) s
                                              WHERE  (   DBMS_LOB.Compare(p.SQL_Text, s.SQL_Text) = 0
                                                      OR s.SQL_Patch = p.Name
                                                     )
                                             ", @sql_id].concat(!PackLicense.none_licensed? ? [get_dbid, @sql_id] : [])

    result = "
-- Script for establishing SQL patch for SQL-ID='#{@sql_id}'
-- Generated by Panorama at #{Time.now}
-- Executing this script allows you to add optimizer hints that are used for execution of this SQL.
-- This allows you to transparently influence execution plan without any change of the calling application.
-- Existing SQL-patches for SQLs are shown by Panorama in SQL-details view.
-- All existing SQL-patches are listed in Panorama via menu 'SGA/PGA-details' / 'SQL plan management' / 'SQL patches'

-- Attributes that must be adjusted by you in this script for parameters:
--   - 'hint_text'   Place your optimizer hints here.
--                   Be aware that query block names and table-aliases must be used in optimizer hints
--                   with the final query block name (with hash) from QBLOCK_NAME and the table name + original query block name from OBJECT_ALIAS of v$SQL_PLAN!
--                   Panorama shows query block name and alias in execution plan view by mouse over hint on column \"Object name\"
--                    or as additional columns \"Query block name\" and \"Object alias\".
--                   Example: \"FULL(@SEL$E029B2FF tab@SEL$2)\" where \"tab\" ist the table alias used in SQL-statement
--   - 'decription'  describe purpose of SQL-patch

-- Execute this as SYSDBA or user with the grant \"ADMINISTER SQL MANAGEMENT OBJECT\"
    -- On Pluggable database execute it connected to PDB, not CDB
-- Keep in mind that the SQL cursor must be present in SGA (V$SQL) to create a SQL patch this way

#{ "-- Drop already existing SQL-Patch for this SQL before applying new patch
EXEC DBMS_SQLDiag.Drop_SQL_Patch('#{existing_patch_for_sql}');
" if !existing_patch_for_sql.nil?}
#{
  get_db_version >= '12.2' ?
      "
DECLARE
  patch_name VARCHAR2(32767);
BEGIN
  patch_name := sys.DBMS_SQLDiag.create_SQL_patch(
    sql_id      => '#{@sql_id}'," :
      "
BEGIN
  sys.DBMS_SQLDiag_Internal.i_create_patch(
    sql_text    => '#{sql_escape(sql_text)}',"
}
    hint_text   => '< my personal hint>',
    name        => '#{patch_name}',
    description => 'My personal description for patch'
  );
END;
/


-- ############# To remove the SQL-patch if not needed anymore execute this as SYSDBA or with the needed grant #############
-- EXEC DBMS_SQLDiag.Drop_SQL_Patch('#{patch_name}');

-- ############# To force a hard parse of the SQL at next execution to apply the patch you can execute as SYSDBA: #############
/*
BEGIN
  FOR cu IN (SELECT RAWTOHEX(Address) Address, Hash_Value FROM v$SQLArea WHERE SQL_ID='#{@sql_id}') LOOP
    DBMS_SHARED_POOL.PURGE (cu.address||', '||cu.hash_value, 'C');
    DBMS_OUTPUT.PUT_LINE('Existing cursor for SQL-ID=#{@sql_id} removed from SGA');
  END LOOP;
END;
/
*/

"

    respond_to do |format|
      format.html {render :html => render_code_mirror(result) }
    end
  end

  def generate_drop_sql_patch_sql
    sql_patch  = prepare_param :sql_patch

    @code = "EXEC DBMS_SQLDiag.Drop_SQL_Patch('#{sql_patch}');"
    @caption = "Code for drop of SQL Patch"
    render_partial :show_generated_code
  end


  def list_resize_operations_historic
    save_session_time_selection
    @instance     = prepare_param_instance
    @dbid         = prepare_param_dbid
    @time_groupby = params[:time_groupby].to_sym if params[:time_groupby]
    @update_area = get_unique_area_id

    where_string = String.new
    where_values = []

    unless @instance.nil?
      where_string << " AND Instance_Number = ?"
      where_values << @instance
    end

    @min_snap_id, @max_snap_id = get_min_max_snap_ids(@time_selection_start, @time_selection_end, @dbid, raise_if_not_found: true)

    case @time_groupby.to_sym
    when :second then group_by_value = "o.Start_Time"
    when :minute then group_by_value = "TRUNC(o.Start_Time, 'MI')"
    when :hour   then group_by_value = "TRUNC(o.Start_Time, 'HH24')"
    when :day    then group_by_value = "TRUNC(o.Start_Time)"
    when :week   then group_by_value = "TRUNC(o.Start_Time, 'WW')"
    else
      raise "Unsupported value for parameter :groupby (#{@time_groupby})"
    end


    # In 18.3 this SQL leads to error if not restricted to instance:
    # ORA-12801: Fehler in parallelem Abfrage-Server P000 angezeigt
    # ORA-01006: Bind-Variable nicht vorhanden
    result= sql_select_iterator ["
      SELECT #{group_by_value} Group_Value, o.Component, o.Oper_Type, o.Parameter,
             MIN(o.Start_Time)                                Min_Start_Time,
             MAX(o.End_Time)                                  Max_End_Time,
             SUM((o.End_Time - o.Start_Time)*86400)           Duration_Secs,
             SUM(o.Target_Size - o.Initial_Size)/(1024*1024)  Change_MBytes_Target,
             SUM(o.Final_Size - o.Initial_Size)/(1024*1024)   Change_MBytes_Real,
             (MAX(o.Final_Size) KEEP (DENSE_RANK LAST ORDER BY Start_Time))/(1024*1024) Final_Size_MB,
             COUNT(*)                                         Operations_Count,
             SUM(DECODE(o.Status, 'INACTIVE', 1, 0))          Status_Inactive_Count,
             SUM(DECODE(o.Status, 'PENDING', 1, 0))           Status_Pending_Count,
             SUM(DECODE(o.Status, 'COMPLETE', 1, 0))          Status_Complete_Count,
             SUM(DECODE(o.Status, 'CANCELLED', 1, 0))         Status_Cancelled_Count,
             SUM(DECODE(o.Status, 'ERROR', 1, 0))             Status_Error_Count
      FROM   DBA_Hist_Memory_Resize_Ops o
      WHERE  o.Start_Time >= TO_DATE(?, '#{sql_datetime_mask(@time_selection_start)}')
      AND    o.End_Time   <= TO_DATE(?, '#{sql_datetime_mask(@time_selection_end)}')
      #{where_string}
      AND    o.DBID = ?
      AND    o.Snap_ID BETWEEN ? AND ?
      GROUP BY #{group_by_value}, o.Component, o.Oper_Type, o.Parameter
      ORDER BY #{group_by_value}, o.Component, o.Oper_Type, o.Parameter
    ", @time_selection_start, @time_selection_end, @dbid, @min_snap_id, @max_snap_id].concat(where_values)

    result_hash = {}
    pivot_column_tags = {}
    resulting_sizes = {}
    @pivot_columns = []
    result.each do |r|
      column_key = "#{r.component}_#{r.parameter}_#{r.oper_type}"

      unless pivot_column_tags.has_key?(column_key)
        pivot_column_tags[column_key] = 1
        @pivot_columns << {caption:     "#{r.component} #{r.oper_type} resized MB",
                           sort_key:    "#{r.component} #{r.oper_type}",
                           data:        proc{|rec| historic_resize_link_ops(@update_area, rec, fn((rec["#{column_key}_real"] ? rec["#{column_key}_real"] : 0), 2), rec["#{column_key}_real"], r.component, r.oper_type)},
                           title:       "Sum MBytes of real size changes for resize operations in considered period on:\nComponent = #{r.component}\nParameter = #{r.parameter}\nOperation type = #{r.oper_type}",
                           data_title:  proc{|rec| "%t\nNumber of MBytes targeted for operation = #{fn(rec["#{column_key}_target"], 2)}"},
                           align:       "right"
        }

      end

      resulting_sizes[r.component] = r.final_size_mb

      unless result_hash.has_key?(r.group_value)                                # initiate new record
        result_hash[r.group_value] = {
            min_start_time:           r.min_start_time,
            max_end_time:             r.max_end_time,
            duration_secs:            0,
            operations_count:         0
        }
      end

      record = result_hash[r.group_value]                                       # get shortcut for existing record

      record[:min_start_time]   = r.min_start_time        if r.min_start_time < record[:min_start_time]
      record[:max_end_time]     = r.max_end_time          if r.max_end_time   > record[:max_end_time]
      record[:duration_secs]    += r.duration_secs
      record[:operations_count] += r.operations_count

      record["#{column_key}_target"] = 0 unless record.has_key?("#{column_key}_target")
      record["#{column_key}_target"] += r.change_mbytes_target

      record["#{column_key}_real"] = 0 unless record.has_key?("#{column_key}_real")
      record["#{column_key}_real"] += r.change_mbytes_target

      resulting_sizes.each do |key, value|                                      # Ensure that resulting sizes occur on every record starting with first occurrence
        record["#{key}_resulting_size"] =  value
      end

    end


    resulting_sizes.each do |key, value|                                      # add column definition for all resulting sizes
      @pivot_columns << {caption:     "#{key} final size MB",
                         sort_key:    "#{key} x",
                         data:        proc{|rec| historic_resize_link_ops(@update_area, rec, fn(rec["#{key}_resulting_size"], 2), rec["#{key}_resulting_size"], key, nil)       },
                         title:       "Final size of component at the end of considered period on:\nComponent = #{key}",
                         align:       "right"
      }
    end
    @pivot_columns.sort! {|a, b| a[:sort_key] <=> b[:sort_key]}

    @result = []
    result_hash.each do |key, value|
      value.extend SelectHashHelper
      @result << value
    end

    # Fill missing values from begin until first occ    urrence of value, resulting_sizes has values of last record
    @result.reverse.each do |r|

    end

    render_partial
  end

  def list_resize_operations_historic_single_record
    @time_selection_start = params[:time_selection_start]
    @time_selection_end   = params[:time_selection_end]
    @instance     = prepare_param_instance
    @dbid         = prepare_param_dbid
    @component    = params[:component]
    @component    = nil if @component == ''

    @oper_type    = params[:oper_type]
    @oper_type    = nil if @oper_type == ''

    where_string = String.new
    where_values = []

    unless @instance.nil?
      where_string << " AND Instance_Number = ?"
      where_values << @instance
    end

    unless @component.nil?
      where_string << " AND Component = ?"
      where_values << @component
    end

    unless @oper_type.nil?
      where_string << " AND oper_type = ?"
      where_values << @oper_type
    end

    @min_snap_id, @max_snap_id = get_min_max_snap_ids(@time_selection_start, @time_selection_end, @dbid, raise_if_not_found: true)

    @result = sql_select_iterator ["
      SELECT *
      FROM   DBA_Hist_Memory_Resize_Ops
      WHERE  DBID = ?
      AND    Snap_ID BETWEEN ? AND ?
      AND    Start_Time + #{client_tz_offset_days} >= TO_DATE(?, '#{sql_datetime_mask(@time_selection_start)}')
      AND    End_Time   + #{client_tz_offset_days} <= TO_DATE(?, '#{sql_datetime_mask(@time_selection_end)}')
      #{where_string}
      ORDER BY Start_Time
    ", @dbid, @min_snap_id, @max_snap_id, @time_selection_start, @time_selection_end].concat(where_values)

    render_partial
  end

  # Optional parameter dbid: read SQL text from AWR instead of SGA
  def expand_sql_text
    sql_text, parsing_schema_name = sql_text_for_analysis(prepare_param(:sql_id), prepare_param(:dbid), prepare_param(:parsing_schema_name))
    expanded_sql = SqlTextExpander.expand(sql_text, parsing_schema: parsing_schema_name)

    formatted_sql = format_sql(expanded_sql, params[:window_width])

    formatted_sql
        .remove!('"')                                                           # remove all " from result
        .gsub!(/A[0123456789].*/){|s| s.downcase }                              # switch table aliases (Ann) to downcase

    respond_to do |format|
      format.html {render :html => render_code_mirror(formatted_sql) }
    end


  end

  # Show the tables, join conditions and filter conditions of a SQL statement as Graphviz chart, parsed by IslandSQL
  # Optional parameter dbid: read SQL text from AWR instead of SGA
  def show_sql_join_graph
    @current_update_area  = prepare_param :update_area
    @sql_id               = prepare_param :sql_id
    @dbid                 = prepare_param :dbid
    @parsing_schema_name  = prepare_param :parsing_schema_name
    @rankdir              = prepare_param :rankdir, default: 'LR'
    raise "Unsupported value for rankdir" unless ['LR', 'TB'].include? @rankdir
    @expand               = prepare_param(:expand, default: '1') == '1'
    @merge_views          = prepare_param(:merge_views, default: '1') == '1'

    sql_text, parsing_schema_name = sql_text_for_analysis(@sql_id, @dbid, @parsing_schema_name)
    @expand_error = nil
    if @expand                                                                  # replace views by their SQL text before analysis
      begin
        sql_text = SqlTextExpander.expand(sql_text, parsing_schema: parsing_schema_name)
      rescue Exception => e                                                     # show the graph for the original SQL text instead
        @expand_error = e.message[/ORA-\d+.*/] || e.message.lines.first
      end
    end

    result = SqlJoinGraph.build(sql_text, rankdir: @rankdir, merge_inline_views: @merge_views) do |objects|
      join_graph_num_rows(objects, parsing_schema_name)
    end
    @syntax_errors  = result[:syntax_errors]
    @digraph        = result[:dot]
    @graph_objects  = result[:objects]
    render_partial
  end

  def list_historic_sga_components
    @instance = prepare_param_instance
    save_session_time_selection  # werte in session puffern
    dbid          = prepare_param_dbid
    pool_details  = prepare_param(:pool_details) == '1'

    where_string = String.new
    where_values = []
    if @instance
      where_string << " AND s.Instance_Number = ?"
      where_values << @instance
    end

    sgastat = sql_select_iterator ["SELECT #{awr_snapshot_ts_round('ss.Begin_Interval_Time')} Rounded_Begin_Interval_Time,
                                           #{pool_details ? "DECODE(s.Pool, NULL, '', s.Pool||' / ')||s.Name" : "NVL(s.Pool, s.Name) "} Pool,
                                           s.Bytes/(1024*1024) MBytes
                                    FROM   DBA_Hist_SGAStat s
                                    JOIN   DBA_hist_Snapshot ss ON ss.DBID = s.DBID AND ss.Instance_Number = s.Instance_Number AND ss.Snap_ID = s.Snap_ID
                                    WHERE  ss.Begin_Interval_Time+#{client_tz_offset_days}  >= TO_TIMESTAMP(?, '#{sql_datetime_mask(@time_selection_start)}')
                                    AND    ss.End_Interval_Time+#{client_tz_offset_days}    <= TO_TIMESTAMP(?, '#{sql_datetime_mask(@time_selection_end)}')
                                    AND    s.DBID = ?
                                    #{where_string}
                                    ORDER BY 1
                                    ", @time_selection_start, @time_selection_end, dbid].concat(where_values)
    pools = {}
    result_hash ={}                                                             # Rounded_Begin_Interval_Time as key
    sgastat.each do |s|
      unless result_hash.has_key?(s.rounded_begin_interval_time)
        result_hash[s.rounded_begin_interval_time] = {
          rounded_begin_interval_time: s.rounded_begin_interval_time,
          total_mb: 0
        }.extend(SelectHashHelper)
      end

      target_hash = result_hash[s.rounded_begin_interval_time]
      target_hash[:total_mb] += s.mbytes unless s.mbytes.nil?
      unless target_hash.has_key?(s.pool)
        target_hash[s.pool] = 0
      end
      target_hash[s.pool] += s.mbytes unless s.mbytes.nil?

      pools[s.pool] = 0 unless pools.has_key?(s.pool)
      pools[s.pool] += s.mbytes unless s.mbytes.nil?
    end
    @sga_stats = result_hash.map{|key, value| value}
    @pools = pools.sort_by {|key,value| value}.map{|x| x[0]}    # pool-names sorted by MBytes
    render_partial
  end

  def list_session_longops
    @instance     = prepare_param_instance
    @sql_id       = prepare_param(:sql_id)
    @sql_exec_id  = prepare_param(:sql_exec_id)
    @sid          = prepare_param(:sid)
    @serial_no    = prepare_param(:serial_no)
    @age          = prepare_param(:age)

    with          = []
    where_string = String.new
    where_values = []

    if @instance
      where_string << " AND l.Inst_ID = ?"
      where_values << @instance
    end

    if @sql_id
      where_string << " AND l.SQL_ID = ?"
      where_values << @sql_id
    end

    if @sql_exec_id
      where_string << " AND l.SQL_Exec_ID = ?"
      where_values << @sql_exec_id
    end

    if @sid
      where_string << " AND (l.SID = ? OR l.QCSID = ?)"  # look for all PQ sessions of a SID if is the coordinator
      where_values << @sid
      where_values << @sid
      if @serial_no
        where_string << " AND (l.QCSID = ? OR l.Serial# = ?)"
        where_values << @sid
        where_values << @serial_no
      end
    end

    if @qc_sid
      where_string << " AND l.QC_Sid = ?"
      where_values << @qc_sid
    end

    if @age == 'current'
      where_string << " AND l.Time_Remaining > 0"
    end

    if @age == 'open_cursor'
      with << "Open_Cursor AS (SELECT /*+ MATERIALIZE */ Inst_ID, SID, SQL_ID, SQL_Exec_ID
                               FROM   gv$Open_Cursor
                               WHERE  SQL_Exec_ID IS NOT NULL)"
      where_string << " AND (l.Inst_ID, l.SID, l.SQL_ID, l.SQL_Exec_ID) IN (
                               SELECT Inst_ID, SID, SQL_ID, SQL_Exec_ID
                               FROM   Open_Cursor
                            )"
    end

    @session_longops = sql_select_all ["#{with.empty? ? "" : "WITH #{with.join(', ')}"}
                                        SELECT l.*, l.Serial# Serial_No,
                                               o.Object_Type, o.Owner, o.Object_Name, o.SubObject_Name,
                                               CASE WHEN o.Owner = l.Target_Owner AND o.Object_Name = l.Target_Table_Name THEN 'YES' /* Table is accessed */
                                               ELSE CASE WHEN (o.Owner, o.Object_Name) IN (SELECT i.Owner, i.Index_Name
                                                                                           FROM   DBA_Indexes i
                                                                                           WHERE  i.Table_Owner = l.Target_Owner AND i.Table_Name = l.Target_Table_Name
                                                                                          ) THEN 'YES' /* Index of table is accessed */
                                                    ELSE 'NO' END /* Object determined by Row_Wait_Obj# is not valid / does not belong to target table */
                                               END Object_Belongs_To_Target_Table
                                        FROM   (SELECT l.*,
                                                       CASE WHEN l.OpName = 'Sort Output' THEN NULL
                                                       ELSE l.Last_Update_Time + l.Time_Remaining / 86400 END End_Time,
                                                       CASE WHEN INSTR(l.Target, '.') > 0 THEN SUBSTR(l.Target, 1, INSTR(l.Target, '.')-1) END Target_Owner,
                                                       CASE WHEN INSTR(l.Target, '.') > 0 THEN SUBSTR(l.Target, INSTR(l.Target, '.')+1) END Target_Table_Name
                                                FROM   gv$Session_Longops l
                                               ) l
                                        LEFT OUTER JOIN gv$Session s ON s.Inst_ID = l.Inst_ID AND s.SID = l.SID AND s.Serial# = l.Serial# AND s.SQL_ID = l.SQL_ID AND s.SQL_Exec_ID = l.SQL_Exec_ID
                                                                     AND s.Row_Wait_Obj# IS NOT NULL AND s.Row_Wait_Obj# != -1 AND l.Time_Remaining > 0
                                        LEFT OUTER JOIN DBA_Objects o ON o.Object_ID = s.Row_Wait_Obj#
                                        WHERE  1=1 #{where_string}
                                        ORDER BY l.Start_Time DESC"].concat(where_values)

    render_partial
  end

  private

  # Get the SQL text and the parsing schema for analysis of a SQL, from SGA or from AWR if dbid is given
  # @param [String] sql_id
  # @param [String] dbid DBID of AWR or nil for SGA
  # @param [String] parsing_schema_name Parsing schema if already known, else determined from SGA or AWR
  # @return [Array] SQL text, parsing schema name
  # Number of rows of all tables of the join graph, selected from DBA_Tables in one call
  # @param objects [Array] Hash with :id, :owner (nil if not qualified), :name
  # @param default_owner [String] owner for unqualified table names
  # @return [Hash] node id => Hash with :num_rows (formatted number of rows) and :last_analyzed (formatted date)
  def join_graph_num_rows(objects, default_owner)
    keys = objects.map { |o| [o[:owner] || default_owner, o[:name]] }
    pairs = keys.select { |owner, _name| owner }.uniq.first(1000)               # max. 1000 elements in IN list
    return {} if pairs.empty?
    num_rows = {}
    sql_select_all(["SELECT Owner, Table_Name, Num_Rows, Last_Analyzed FROM DBA_Tables
                     WHERE  (Owner, Table_Name) IN (#{pairs.map { '(?, ?)' }.join(', ')})
                     AND    Num_Rows IS NOT NULL", *pairs.flatten]).each do |r|
      num_rows[[r.owner, r.table_name]] = r
    end
    result = {}
    objects.each_with_index do |o, i|
      r = num_rows[keys[i]]
      result[o[:id]] = { num_rows: fn(r.num_rows), last_analyzed: localeDateTime(r.last_analyzed) } if r
    end
    result
  end

  def sql_text_for_analysis(sql_id, dbid, parsing_schema_name)
    if dbid
      sql_text = sql_select_one ["SELECT SQL_Text FROM DBA_Hist_SQLText WHERE DBID = ? AND SQL_ID = ?", dbid, sql_id]
      raise PopupMessageException.new("SQL-ID '#{sql_id}' not found in DBA_Hist_SQLText for DBID = #{dbid}") if sql_text.nil?
      parsing_schema_name ||= sql_select_one ["SELECT MIN(Parsing_Schema_Name) FROM DBA_Hist_SQLStat WHERE DBID = ? AND SQL_ID = ?", dbid, sql_id]
    else
      sql_area = sql_select_first_row ["SELECT SQL_FullText, Parsing_Schema_Name FROM gv$SQLArea WHERE SQL_ID = ? AND RowNum < 2", sql_id]
      raise PopupMessageException.new("SQL-ID '#{sql_id}' not found in gv$SQLArea") if sql_area.nil?
      sql_text = sql_area.sql_fulltext
      parsing_schema_name ||= sql_area.parsing_schema_name
    end
    [sql_text, parsing_schema_name]
  end
end
