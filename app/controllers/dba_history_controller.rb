# encoding: utf-8

class DbaHistoryController < ApplicationController
  include DbaHelper
  include DbaHistoryHelper
  include DbaHelper
  include ExplainPlanHelper
  include ActionView::Helpers::SanitizeHelper

  def list_segment_stat_historic_sum
    @instance         = prepare_param_instance
    @dbid             = prepare_param_dbid
    @show_partitions  = params[:show_partitions]
    @object_name      = params[:ObjectName]
    @object_name      = nil if @object_name == ""
    save_session_time_selection  # werte in session puffern

    @segment_sums = sql_select_iterator ["
      WITH Objects AS (SELECT /*+ NO_MERGE MATERIALIZE */ Object_ID, Owner, Object_Name, SubObject_Name, Object_Type
                       FROM DBA_Objects
                      ),
           Hist_SQL_Plan AS (SELECT /*+ NO_MERGE MATERIALIZE */ Object_Owner, Object_Name, COUNT(DISTINCT SQL_ID) SQL_IDs
                             FROM   DBA_Hist_SQL_Plan po
                             WHERE  po.DBID = ?
                             GROUP BY Object_Owner, Object_Name
                            ),
           Segments AS (SELECT /*+ NO_MERGE MATERIALIZE */ Owner, Segment_Name, Partition_Name, SUM(Bytes)/(1024*1024) MBytes
                        FROM   DBA_Segments
                        GROUP BY Owner, Segment_Name, Partition_Name
                       )
      SELECT /* Panorama-Tool Ramm */ s.Instance_Number,
             NVL(o.Owner, '[Unknown]') Owner,
             NVL(o.Object_Name, '[Object-ID = '||MIN(s.Obj#)||']') Object_Name,
             DECODE(o.Object_Name, NULL, MIN(s.Obj#), NULL) NVL_Object_ID,    -- Eindeutige Object-ID, wenn kein Match in DBA_Objects stattfand
             o.Object_Type,
             SUM(po.SQL_IDs) SQL_IDs,
             #{@show_partitions=="1" ? "o.subObject_Name" : "''"} subObject_Name,
             MIN(s.Min_Snap_ID)                 Min_Snap_ID,
             MAX(s.Max_Snap_ID)                 Max_Snap_ID,
             SUM(w.Time_Waited_Secs)            Time_Waited_Secs,
             AVG(w.Time_Waited_Avg_ms)          Time_Waited_Avg_ms,
             MAX(s.Snaps)                       Snaps,
             SUM(Logical_reads_Delta)           Logical_Reads_Delta,
             SUM(Buffer_Busy_waits_Delta)       Buffer_Busy_waits_Delta,
             SUM(DB_Block_Changes_Delta)        DB_Block_Changes_Delta,
             SUM(Physical_Reads_Delta)          Physical_Reads_Delta,
             SUM(Physical_Writes_Delta)         Physical_Writes_Delta,
             SUM(Physical_Reads_Direct_Delta)   Physical_Reads_Direct_Delta,
             SUM(Physical_Writes_Direct_Delta)  Physical_Writes_Direct_Delta,
             SUM(ITL_Waits_Delta)               ITL_waits_Delta,
             SUM(Row_Lock_Waits_Delta)          Row_Lock_Waits_Delta,
             SUM(GC_CR_Blocks_Served_Delta)     GC_CR_Blocks_Served_Delta,
             SUM(GC_CU_Blocks_Served_Delta)     GC_CU_Blocks_Served_Delta,
             SUM(GC_Buffer_Busy_Delta)          GC_Buffer_Busy_Delta,
             SUM(GC_CR_Blocks_Received_Delta)   GC_CR_Blocks_Received_Delta,
             SUM(GC_CU_Blocks_Received_Delta)   GC_CU_Blocks_Received_Delta,
             SUM(Max_Space_Used_Total_MB)       Max_Space_Used_Total_MB,
             SUM(Max_Space_Allocated_Total_MB)  Max_Space_Allocated_Total_MB,
             SUM(Space_Allocated_Delta)/(1024*1024) Space_Allocated_Delta_MB,
             SUM(Table_Scans_Delta)             Table_Scans_Delta,
             (#{@show_partitions=="1" ?
               "CASE
                WHEN o.Object_Type = 'TABLE' 
                     THEN (SELECT Num_Rows FROM DBA_All_Tables t
                             WHERE t.Owner      = o.Owner
                             AND   t.Table_Name = o.Object_Name)
                WHEN o.Object_Type = 'TABLE PARTITION'
                     THEN (SELECT Num_Rows FROM DBA_Tab_Partitions t
                             WHERE t.Table_Owner = o.Owner
                             AND   t.Table_Name = o.Object_Name
                             AND   t.Partition_Name = o.SubObject_Name)
                WHEN o.Object_Type = 'TABLE SUBPARTITION'
                     THEN (SELECT Num_Rows FROM DBA_Tab_SubPartitions t
                             WHERE t.Table_Owner = o.Owner
                             AND   t.Table_Name = o.Object_Name
                             AND   t.SubPartition_Name = o.SubObject_Name)
                WHEN o.Object_Type = 'INDEX'
                     THEN (SELECT Num_Rows FROM DBA_Indexes i
                             WHERE i.Owner      = o.Owner
                             AND   i.Index_Name = o.Object_Name)
                WHEN o.Object_Type = 'INDEX PARTITION'
                     THEN (SELECT Num_Rows FROM DBA_Ind_Partitions i
                             WHERE i.Index_Owner = o.Owner
                             AND   i.Index_Name = o.Object_Name
                             AND   i.Partition_Name = o.SubObject_Name)
                WHEN o.Object_Type = 'INDEX SUBPARTITION'
                     THEN (SELECT Num_Rows FROM DBA_Ind_SubPartitions i
                             WHERE i.Index_Owner = o.Owner
                             AND   i.Index_Name = o.Object_Name
                             AND   i.SubPartition_Name = o.SubObject_Name)
                ELSE NULL END"  :
               "CASE
                  WHEN o.Object_Type IN ('TABLE', 'TABLE PARTITION', 'TABLE SUBPARTITION') THEN
                    (SELECT Num_Rows FROM DBA_All_Tables t
                    WHERE t.Owner = o.Owner
                    AND   t.Table_Name = o.Object_Name)
                  WHEN o.Object_Type IN ('INDEX', 'INDEX PARTITION', 'INDEX SUBPARTITION') THEN
                    (SELECT Num_Rows FROM DBA_Indexes i
                    WHERE i.Owner = o.Owner
                    AND   i.Index_Name = o.Object_Name)
                ELSE NULL END"
               })                                 Num_Rows,
               SUM(segs.MBytes)                   MBytes
      FROM   (
              SELECT /*+ NO_MERGE */ s.Obj#,
                     s.Instance_Number,
                     MIN(s.Snap_ID)                     Min_Snap_ID,
                     MAX(s.Snap_ID)                     Max_Snap_ID,
                     COUNT(DISTINCT s.Snap_ID)          Snaps,
                     SUM(Logical_reads_Delta)           Logical_Reads_Delta,
                     SUM(Buffer_Busy_waits_Delta)       Buffer_Busy_waits_Delta,
                     SUM(DB_Block_Changes_Delta)        DB_Block_Changes_Delta,
                     SUM(Physical_Reads_Delta)          Physical_Reads_Delta,
                     SUM(Physical_Writes_Delta)         Physical_Writes_Delta,
                     SUM(Physical_Reads_Direct_Delta)   Physical_Reads_Direct_Delta,
                     SUM(Physical_Writes_Direct_Delta)  Physical_Writes_Direct_Delta,
                     SUM(ITL_Waits_Delta)               ITL_Waits_Delta,
                     SUM(Row_Lock_Waits_Delta)          Row_Lock_Waits_Delta,
                     SUM(GC_CR_Blocks_Served_Delta)     GC_CR_Blocks_Served_Delta,
                     SUM(GC_CU_Blocks_Served_Delta)     GC_CU_Blocks_Served_Delta,
                     SUM(GC_Buffer_Busy_Delta)          GC_Buffer_Busy_Delta,
                     SUM(GC_CR_Blocks_Received_Delta)   GC_CR_Blocks_Received_Delta,
                     SUM(GC_CU_Blocks_Received_Delta)   GC_CU_Blocks_Received_Delta,
                     MAX(Space_Used_Total)/(1024*1024)  Max_Space_Used_Total_MB,
                     MAX(Space_Allocated_Total)/(1024*1024) Max_Space_Allocated_Total_MB,
                     MAX(Space_Allocated_Total) KEEP (DENSE_RANK LAST ORDER BY s.Snap_ID) -
                     MIN(Space_Allocated_Total) KEEP (DENSE_RANK FIRST ORDER BY s.Snap_ID) Space_Allocated_Delta,
                     SUM(Table_Scans_Delta)             Table_Scans_Delta
              from DBA_HIST_SEG_STAT s
              WHERE  (s.DBID, s.Snap_ID, s.Instance_Number) IN (
                      SELECT /*+ NO_MERGE ORDERED */ ss.DBID, ss.Snap_ID, ss.Instance_Number
                      FROM   DBA_Hist_Snapshot ss
                      LEFT OUTER JOIN (SELECT DBID, Instance_Number, MAX(Snap_ID) Snap_ID FROM dba_hist_snapshot WHERE Begin_Interval_time+#{client_tz_offset_days}  < TO_TIMESTAMP(?, '#{sql_datetime_mask(@time_selection_start)}') GROUP BY DBID, Instance_Number) s1 ON s1.Instance_Number = ss.Instance_Number AND s1.DBID = ss.DBID
                      JOIN            (SELECT DBID, Instance_Number, MIN(Snap_ID) Snap_ID FROM dba_hist_snapshot WHERE Begin_Interval_time+#{client_tz_offset_days} >= TO_TIMESTAMP(?, '#{sql_datetime_mask(@time_selection_start)}') GROUP BY DBID, Instance_Number) s2 ON s2.Instance_Number = ss.Instance_Number AND s2.DBID = ss.DBID
                      LEFT OUTER JOIN (SELECT DBID, Instance_Number, MIN(Snap_ID) Snap_ID FROM dba_hist_snapshot WHERE End_Interval_time+#{client_tz_offset_days}    > TO_TIMESTAMP(?, '#{sql_datetime_mask(@time_selection_end)}') GROUP BY DBID, Instance_Number) e1 ON e1.Instance_Number = ss.Instance_Number AND e1.DBID = ss.DBID
                      JOIN            (SELECT DBID, Instance_Number, MAX(Snap_ID) Snap_ID FROM dba_hist_snapshot WHERE End_Interval_time+#{client_tz_offset_days}   <= TO_TIMESTAMP(?, '#{sql_datetime_mask(@time_selection_end)}') GROUP BY DBID, Instance_Number) e2 ON e2.Instance_Number = ss.Instance_Number AND e2.DBID = ss.DBID
                      WHERE  ss.Snap_ID >= NVL(s1.Snap_ID, s2.Snap_ID)
                      AND    ss.Snap_ID <= NVL(e1.Snap_ID, e2.Snap_ID)
                      AND    ss.DBID = ?
                    )
              #{ @instance ? " AND s.Instance_Number =#{@instance}" : ""}
              GROUP BY s.Obj#, s.Instance_Number
             ) s
      LEFT OUTER JOIN   Objects o ON o.Object_ID = s.Obj#
      LEFT OUTER JOIN   (SELECT /*+ NO_MERGE*/ Instance_Number, Current_Obj#,
                                Count(*)*10 Time_Waited_Secs,
                                AVG(Wait_Time+Time_Waited)/1000 Time_Waited_Avg_ms
                         FROM   DBA_Hist_Active_Sess_History s
                         WHERE  DBID = ?
                         AND    Sample_Time+#{client_tz_offset_days} BETWEEN TO_TIMESTAMP(?, '#{sql_datetime_mask(@time_selection_start)}') AND TO_TIMESTAMP(?, '#{sql_datetime_mask(@time_selection_end)}')
                         #{ @instance ? " AND s.Instance_Number =#{@instance}" : ""}
                         AND    NVL(s.Event, s.Session_State) != 'PX Deq Credit: send blkd' -- dieser Event wird als Idle-Event gewertet
                         GROUP BY Instance_Number, Current_Obj#
                        ) w ON w.Instance_Number = s.Instance_Number AND w.Current_Obj# = s.Obj#
      LEFT OUTER JOIN   Hist_SQL_Plan po ON po.Object_Owner = o.Owner AND po.Object_Name = o.Object_Name
      LEFT OUTER JOIN   Segments segs    ON segs.Owner = o.Owner AND segs.Segment_Name = o.Object_Name AND NVL(segs.Partition_Name, '1') = NVL(o.SubObject_Name, '1')
      #{@object_name ? " WHERE o.Object_Name LIKE UPPER('%#{@object_name}%') " : "" }
      -- Gruppierung ueber Partitionen hinweg
      GROUP BY s.Instance_Number, o.Object_Type, o.Owner, o.Object_Name#{@show_partitions=="1" ? ", o.subObject_Name" : ""},
               NVL(o.Object_Name, s.Obj#) -- Nicht existierende Objekte nach Object_ID separieren
      ORDER BY SUM(w.Time_Waited_Secs) DESC NULLS LAST
    ", @dbid, @time_selection_start, @time_selection_start, @time_selection_end, @time_selection_end, @dbid, @dbid, @time_selection_start, @time_selection_end]

    render_partial
  end # list_segment_stat_historic_sum

  # Anzeige einzelner Snapshots
  def list_segment_stat_hist_detail
    @instance       = prepare_param_instance
    @dbid           = prepare_param_dbid
    @time_selection_start = params[:time_selection_start]
    @time_selection_start = nil if @time_selection_start == ''
    @time_selection_end   = params[:time_selection_end]
    @time_selection_end   = nil if @time_selection_end == ''
    @owner          = params[:owner]
    @object_name    = params[:object_name]
    @subobject_name = params[:subobject_name]
    @subobject_name = nil if @subobject_name == ''
    min_snap_id     = params[:min_snap_id]
    min_snap_id     = nil if min_snap_id == ''
    max_snap_id     = params[:max_snap_id]
    max_snap_id     = nil if max_snap_id == ''

    where_string = 'AND s.DBID = ?'.dup
    where_values = [@dbid]

    group_criteria = "CAST(Begin_Interval_Time + INTERVAL '0.5' SECOND AS DATE)" # Ensure that multiple RAC instances are rounded into one grouped row

    if @instance
      where_string << " AND s.Instance_Number = ?"
      where_values << @instance
      group_criteria = "sn.Begin_Interval_Time"
    end

    if min_snap_id && max_snap_id
      where_string << " AND s.Snap_ID BETWEEN ? AND ?"
      where_values << min_snap_id
      where_values << max_snap_id
    end

    object_where_string = String.new
    object_where_values = []

    if @subobject_name
      object_where_string << " AND SubObject_Name=?"
      object_where_values << @subobject_name
    end

    @segment_details = sql_select_iterator ["\
     SELECT /* Panorama-Tool Ramm */ * FROM (
            Select /*+ NO_MERGE */
                   #{group_criteria} Begin_Interval_Time,
                   SUM(Logical_reads_Delta)       Logical_reads_Delta,
                   SUM(Buffer_Busy_waits_Delta)   Buffer_Busy_waits_Delta,
                   SUM(DB_Block_Changes_Delta)    DB_Block_Changes_Delta,
                   SUM(Physical_Reads_Delta)      Physical_Reads_Delta,
                   SUM(Physical_Writes_Delta)     Physical_Writes_Delta,
                   SUM(Physical_Reads_Direct_Delta) Physical_Reads_Direct_Delta,
                   SUM(Physical_Writes_Direct_Delta) Physical_Writes_Direct_Delta,
                   SUM(ITL_waits_Delta)           ITL_waits_Delta,
                   SUM(Row_Lock_Waits_Delta)      Row_Lock_Waits_Delta,
                   SUM(GC_Buffer_Busy_Delta)      GC_Buffer_Busy_Delta,
                   SUM(GC_CR_Blocks_Received_Delta) GC_CR_Blocks_Received_Delta,
                   SUM(GC_CU_Blocks_Received_Delta) GC_CU_Blocks_Received_Delta,
                   SUM(Space_Used_Total)/(1024*1024)      Space_Used_Total_MB,
                   SUM(Space_Allocated_Total)/(1024*1024) Space_Allocated_Total_MB,
                   SUM(Table_Scans_Delta)         Table_Scans_Delta
            FROM   DBA_HIST_SEG_STAT s
            JOIN   DBA_hist_snapshot sn ON sn.DBID = s.DBID AND sn.Instance_Number = s.Instance_Number AND sn.Snap_ID = s.Snap_ID
            WHERE  s.Obj# IN (
                              SELECT Object_ID FROM DBA_Objects
                              WHERE  Owner=?
                              AND    Object_Name=?
                              #{object_where_string}
                             )
            #{where_string}
            GROUP BY #{group_criteria}
            )
     ORDER BY 1
    ", @owner, @object_name].concat(object_where_values).concat(where_values)

    render_partial :list_segment_stat_historic_detail
  end #list_segment_stat_hist_detail

  # Anzeige der im Zeitraum mit dem Objekt ausgefuhrten SQL-Statements
  def list_segment_stat_hist_sql
    @instance       = prepare_param_instance
    @time_selection_start = params[:time_selection_start]
    @time_selection_end   = params[:time_selection_end]
    @owner          = params[:owner]
    @object_name    = params[:object_name]
    @dbid           = prepare_param_dbid

    @sqls = sql_select_iterator ["
        SELECT /* Panorama-Tool Ramm */ sql.*,
               (SELECT TO_CHAR(SUBSTR(SQL_Text,1,100)) FROM DBA_Hist_SQLText t WHERE t.DBID=sql.DBID AND t.SQL_ID=sql.SQL_ID) SQL_Text
        FROM   (
                SELECT /*+ NO_MERGE ORDERED */ s.DBID, s.SQL_ID, s.Instance_number, s.Parsing_Schema_Name,
                       MAX(s.Plan_Hash_Value) KEEP (DENSE_RANK LAST ORDER BY s.Snap_ID) Last_Plan_Hash_Value,
                       SUM(Executions_Delta)              Executions,
                       SUM(Elapsed_Time_Delta)/1000000    Elapsed_Time_Secs,
                       SUM(ELAPSED_TIME_Delta/1000000) / DECODE(SUM(EXECUTIONS_Delta), 0, 1, SUM(EXECUTIONS_Delta)) ELAPSED_TIME_SECS_PER_EXECUTE,
                       SUM(CPU_Time_Delta)/1000000        CPU_Time_Secs,
                       SUM(Disk_Reads_Delta)              Disk_Reads,
                       SUM(Buffer_Gets_Delta)             Buffer_Gets,
                       SUM(Rows_Processed_Delta)          Rows_Processed,
                       MIN(s.Snap_ID)                     Min_Snap_ID,
                       MAX(s.Snap_ID)                     Max_Snap_ID
                FROM   dba_hist_snapshot snap
                JOIN   DBA_Hist_SQLStat s ON s.DBID=snap.DBID AND s.Instance_Number=snap.Instance_Number AND s.Snap_ID=snap.Snap_ID
                WHERE  snap.Instance_Number= ?
                AND    snap.Begin_Interval_time+#{client_tz_offset_days} > TO_TIMESTAMP(?, '#{sql_datetime_mask(@time_selection_start)}')
                AND    snap.Begin_Interval_time+#{client_tz_offset_days} < TO_TIMESTAMP(?, '#{sql_datetime_mask(@time_selection_end)}')
                GROUP BY s.DBID, s.SQL_ID, s.Instance_number, s.Parsing_Schema_Name
               ) sql
        JOIN   (SELECT DISTINCT DBID, SQL_ID, Plan_Hash_Value
                FROM   DBA_Hist_SQL_Plan
                WHERE  Object_Owner   = UPPER(?)
                AND    Object_Name    = UPPER(?)
                AND    DBID           = ?
               ) p ON p.DBID = sql.DBID  AND p.SQL_ID = sql.SQL_ID AND p.Plan_Hash_Value = sql.Last_Plan_Hash_Value /* Plan des letzten Statements testen */
        ",
      @instance.to_i, @time_selection_start, @time_selection_end, @owner, @object_name, @dbid]

    render_partial :list_segment_stat_historic_sql
  end #list_segment_stat_hist_sql


  def show_sql_area_historic
    @filter = prepare_param :filter
    render_partial
  end

  def list_sql_area_historic
    filter   = params[:filter]  =="" ? nil : params[:filter]
    instance = prepare_param_instance
    @dbid    = prepare_param_dbid
    sql_id   = prepare_param(:sql_id)&.strip
    username = prepare_param :username
    no_plsql = prepare_param(:include_plsql).nil?

    topSort          = params[:topSort]
    topSort          = 'ElapsedTimeTotal' if topSort.nil? || topSort == ''
    maxResultCount   = params[:maxResultCount]
    maxResultCount   = nil if  maxResultCount == ''
    groupby_instance = params[:groupby_instance] && params[:groupby_instance] != ''

    save_session_time_selection                                                 # Werte puffern fuer spaetere Wiederverwendung

    where_string_instance  = String.new                                         # Filter-Text für nachfolgendes Statement
    where_string_innen     = String.new                                         # Filter-Text für nachfolgendes Statement
    where_string_aussen    = String.new                                         # Filter-Text für nachfolgendes Statement
    where_values = [@time_selection_start, @time_selection_start, @time_selection_end, @time_selection_end, @dbid]          # Filter-werte für nachfolgendes Statement
    if instance
      where_string_instance << " AND Instance_Number = ?"
      where_values << instance.to_i
    end
    if username
      where_string_innen << " WHERE s.Parsing_Schema_Name = UPPER(?)"
      where_values << username
    end
    if sql_id
      where_string_innen << " WHERE s.SQL_ID LIKE '%'||?||'%'"
      where_values << sql_id
    end
    if filter
      where_string_aussen << " AND UPPER(SQL_TEXT) LIKE UPPER('%'||?||'%')"
      where_values << filter
    end

    if no_plsql
      where_string_aussen << " AND t.Command_Type IS NOT NULL AND t.Command_Type != 47" # exclude "PL/SQL EXECUTE" and force inner join to DBA_Hist_SQLText
    end

    where_string_aussen.sub!('AND', 'WHERE') if where_string_aussen.length > 0   # Replace first AND by WHERE
    where_values << maxResultCount if maxResultCount
    @sqls= sql_select_all ["\
      SELECT /* Panorama-Tool Ramm */ *
      FROM (SELECT t.SQL_Text Full_SQL_Text,
                   SUBSTR(t.SQL_Text, 1, 40) SQL_Text, 
                   s.*
      FROM (
          SELECT /*+ NO_MERGE ORDERED */ s.DBID, s.SQL_ID,
                 COUNT(DISTINCT s.Snap_ID)          Sample_Count,
                 CASE WHEN COUNT(DISTINCT s.Instance_number) = 1 THEN MIN(s.Instance_Number) ELSE NULL END Instance_Number,
                 COUNT(DISTINCT s.Instance_number)  Instance_Count,
                 COUNT(DISTINCT p.Plan_Hash_Value)  Plans,    /* Count only existing plans */
                 NVL(Parsing_Schema_Name, '[UNKNOWN]')  Parsing_Schema_Name, /* sollte immer gleich sein in Gruppe */
                 SUM(Executions_Delta)              Executions,
                 SUM(Elapsed_Time_Delta)/1000000    Elapsed_Time_Secs,
                 SUM(ELAPSED_TIME_Delta/1000000) / DECODE(SUM(EXECUTIONS_Delta), 0, 1, SUM(EXECUTIONS_Delta)) ELAPSED_TIME_SECS_PER_EXECUTE,
                 SUM(CPU_Time_Delta)/1000000        CPU_Time_Secs,
                 SUM(Disk_Reads_Delta)              Disk_Reads,
                 SUM(DISK_READS_delta) / DECODE(SUM(EXECUTIONS_Delta), 0, 1, SUM(EXECUTIONS_Delta)) DISK_READS_PER_EXECUTE,
                 SUM(Executions_Delta) / DECODE(SUM(Disk_Reads_Delta), 0, 1, SUM(Disk_Reads_Delta)) Execs_Per_Disk,
                 SUM(Buffer_Gets_Delta)             Buffer_Gets,
                 SUM(BUFFER_GETS_delta) / DECODE(SUM(EXECUTIONS_Delta), 0, 1, SUM(EXECUTIONS_delta)) BUFFER_GETS_PER_EXEC,
                 SUM(BUFFER_GETS_delta) / DECODE(SUM(Rows_Processed_Delta), 0, 1, SUM(Rows_Processed_Delta)) BUFFER_GETS_PER_Row,
                 SUM(Rows_Processed_Delta)          Rows_Processed,
                 SUM(Rows_Processed_Delta) / DECODE(SUM(EXECUTIONS_Delta), 0, 1, SUM(EXECUTIONS_Delta)) Rows_Processed_PER_EXECUTE,
                 SUM(Parse_Calls_Delta)             Parse_Calls,
                 SUM(ClWait_Delta)                  Cluster_Wait_Time,
                 MIN(s.Snap_ID)                     Min_Snap_ID,
                 MAX(s.Snap_ID)                     Max_Snap_ID,
                 MIN(snap.Start_Time)               Start_Time,
                 MAX(snap.End_Time)                 End_Time,
                 MIN(ss.Begin_Interval_Time)        First_Occurrence,
                 MAX(ss.End_Interval_Time)          Last_Occurrence
          FROM   (SELECT  /*+ ORDERED */ s.DBID, s.Instance_Number, NVL(StartMin, StartMax) Start_Snap_ID, NVL(EndMax, EndMin) End_Snap_ID,
                  start_s.Begin_Interval_Time Start_Time, end_s.End_Interval_Time End_Time
                  FROM    (
                           SELECT /*+ NO_MERGE */ DBID, Instance_Number,
                                  MAX(CASE WHEN Begin_Interval_time+#{client_tz_offset_days} <= TO_TIMESTAMP(?, '#{sql_datetime_mask(@time_selection_start)}') THEN Snap_ID ELSE NULL END) StartMin,
                                  MIN(CASE WHEN Begin_Interval_time+#{client_tz_offset_days} >= TO_TIMESTAMP(?, '#{sql_datetime_mask(@time_selection_start)}') THEN Snap_ID ELSE NULL END) StartMax,
                                  MAX(CASE WHEN End_Interval_time+#{client_tz_offset_days} <= TO_TIMESTAMP(?, '#{sql_datetime_mask(@time_selection_end)}') THEN Snap_ID ELSE NULL END) EndMin,
                                  MIN(CASE WHEN End_Interval_time+#{client_tz_offset_days} >= TO_TIMESTAMP(?, '#{sql_datetime_mask(@time_selection_end)}') THEN Snap_ID ELSE NULL END) EndMax
                           FROM   DBA_Hist_Snapshot
                           WHERE  DBID=? #{where_string_instance}
                           GROUP BY Instance_Number, DBID
                  ) s
                  JOIN    DBA_Hist_Snapshot start_s ON start_s.DBID=s.DBID AND start_s.Instance_Number=s.Instance_Number AND start_s.Snap_ID = NVL(StartMin, StartMax)
                  JOIN    DBA_Hist_Snapshot end_s   ON end_s.DBID=s.DBID   AND end_s.Instance_Number=s.Instance_Number   AND end_s.Snap_ID = NVL(EndMax, EndMin)
                 ) snap
          JOIN   DBA_Hist_SQLStat s   ON s.DBID=snap.DBID AND s.Instance_Number=snap.Instance_Number AND s.Snap_ID BETWEEN snap.Start_Snap_ID AND snap.End_Snap_ID
          JOIN   DBA_Hist_Snapshot ss ON ss.DBID=s.DBID   AND ss.Instance_Number=s.Instance_Number   AND ss.Snap_ID = s.Snap_ID -- konkreter Snapshot des SQL
          LEFT OUTER JOIN DBA_Hist_SQL_Plan p ON p.DBID = s.DBID AND p.SQL_ID = s.SQL_ID AND p.Plan_Hash_Value = s.Plan_Hash_Value AND p.ID = 1   /* first record of plan,  count only real execution plans */
          #{where_string_innen}
          GROUP BY s.DBID, s.SQL_ID, s.Parsing_Schema_Name #{', s.Instance_Number' if groupby_instance}
           ) s
      LEFT OUTER JOIN DBA_Hist_SQLText t ON t.DBID = s.DBID AND t.SQL_ID = s.SQL_ID
      #{where_string_aussen}
      ORDER BY #{sql_area_sort_criteria_historic[topSort.to_sym][:sql]} NULLS LAST
      )
      #{'WHERE ROWNUM < ?' if maxResultCount}
      ORDER BY #{sql_area_sort_criteria_historic[topSort.to_sym][:sql]} NULLS LAST"
     ].concat(where_values)

    render_partial :list_sql_area_historic
  end #list_sql_area_historic

  def list_sql_detail_historic
    @instance    = prepare_param_instance
    @sql_id      = params[:sql_id]
    @parsing_schema_name = params[:parsing_schema_name]
    @parsing_schema_name = nil if @parsing_schema_name == ''

    save_session_time_selection   # werte in session puffern
    @dbid        = prepare_param_dbid

    @sql= sql_select_first_row ["\


         WITH Snaps AS (SELECT /*+ NO_MERGE MATERIALIZE ORDERED USE_NL(s start_s end_s) INDEX(start_s) INDEX(end_s) */
                               s.DBID, s.Instance_Number, s.Start_Snap_ID, s.End_Snap_ID,
                               (SELECT /* NO_MERGE FIRST_ROWS(10) */ MIN(h.Sample_Time) FROM DBA_Hist_Active_Sess_History h
                                WHERE  h.DBID = s.DBID AND h.Instance_Number = s.Instance_Number AND h.SQL_ID = ? AND h.Snap_ID BETWEEN s.Start_Snap_ID AND s.End_Snap_ID
                               ) Min_Sample_Time,
                               (SELECT /* NO_MERGE FIRST_ROWS(10) */ MAX(h.Sample_Time) FROM DBA_Hist_Active_Sess_History h
                                WHERE  h.DBID = s.DBID AND h.Instance_Number = s.Instance_Number AND h.SQL_ID = ? AND h.Snap_ID BETWEEN s.Start_Snap_ID AND s.End_Snap_ID
                               ) Max_Sample_Time
                       FROM   (
                                SELECT /*+ NO_MERGE */ DBID, Instance_Number,
                                       COALESCE(MAX(CASE WHEN Begin_Interval_time+#{client_tz_offset_days} <= TO_TIMESTAMP(?, '#{sql_datetime_mask(@time_selection_start)}') THEN Snap_ID ELSE NULL END) /* StartMin */,
                                                MIN(CASE WHEN Begin_Interval_time+#{client_tz_offset_days} >= TO_TIMESTAMP(?, '#{sql_datetime_mask(@time_selection_start)}') THEN Snap_ID ELSE NULL END) /* StartMax */) Start_Snap_ID,
                                       COALESCE(MIN(CASE WHEN End_Interval_time+#{client_tz_offset_days} >= TO_TIMESTAMP(?, '#{sql_datetime_mask(@time_selection_end)}') THEN Snap_ID ELSE NULL END) /* EndMax */,
                                                MAX(CASE WHEN End_Interval_time+#{client_tz_offset_days} <= TO_TIMESTAMP(?, '#{sql_datetime_mask(@time_selection_end)}') THEN Snap_ID ELSE NULL END) /* EndMin */) End_Snap_ID
                                FROM   DBA_Hist_Snapshot
                                WHERE  DBID=? #{'AND Instance_Number=?' if @instance}
                                GROUP BY Instance_Number, DBID
                               ) s
                       )
         SELECT /*+ NO_MERGE ORDERED Panorama-Tool Ramm */
                 NVL(MIN(Parsing_Schema_Name), '[UNKNOWN]')  Parsing_Schema_Name,
                 MAX(s.Plan_Hash_Value) KEEP (DENSE_RANK LAST ORDER BY s.Snap_ID) Last_Plan_Hash_Value,
                 COUNT(DISTINCT p.Plan_Hash_Value)  Plan_Hash_Value_Count,
                 MAX(s.Optimizer_Env_Hash_Value) KEEP (DENSE_RANK LAST ORDER BY s.Snap_ID) Last_Optimizer_Env_Hash_Value,
                 COUNT(DISTINCT s.Optimizer_Env_Hash_Value)  Optimizer_Env_Hash_Value_Count,
                 SUM(Executions_Delta)              Executions,
                 SUM(Fetches_Delta)                 Fetches,
                 SUM(Parse_Calls_Delta)             Parse_Calls,
                 SUM(Sorts_Delta)                   Sorts,
                 SUM(Loads_Delta)                   Loads,
                 SUM(Invalidations_Delta)           Invalidations,
                 CASE WHEN SUM(s.Buffer_Gets_Delta) > 0 AND SUM(s.Disk_Reads_Delta) < SUM(s.Buffer_Gets_Delta) THEN
                 100 * (SUM(s.Buffer_Gets_Delta) - SUM(s.Disk_Reads_Delta)) / GREATEST(SUM(s.Buffer_Gets_Delta), 1) END Hit_Ratio,
                 SUM(Elapsed_Time_Delta)/1000000    Elapsed_Time_Secs,
                 SUM(ELAPSED_TIME_Delta/1000000) / DECODE(SUM(EXECUTIONS_Delta), 0, 1, SUM(EXECUTIONS_Delta)) ELAPSED_TIME_SECS_PER_EXECUTE,
                 SUM(CPU_Time_Delta)/1000000        CPU_Time_Secs,
                 SUM(Disk_Reads_Delta)              Disk_Reads,
                 SUM(DISK_READS_delta) / DECODE(SUM(EXECUTIONS_Delta), 0, 1, SUM(EXECUTIONS_Delta)) DISK_READS_PER_EXECUTE,
                 SUM(Executions_Delta) / DECODE(SUM(Disk_Reads_Delta), 0, 1, SUM(Disk_Reads_Delta)) Execs_Per_Disk,
                 SUM(Buffer_Gets_Delta)             Buffer_Gets,
                 SUM(BUFFER_GETS_delta) / DECODE(SUM(EXECUTIONS_Delta), 0, 1, SUM(EXECUTIONS_delta)) BUFFER_GETS_PER_EXEC,
                 SUM(BUFFER_GETS_delta) / DECODE(SUM(Rows_Processed_Delta), 0, 1, SUM(Rows_Processed_Delta)) BUFFER_GETS_PER_Row,
                 SUM(Rows_Processed_Delta)          Rows_Processed,
                 SUM(Rows_Processed_Delta) / DECODE(SUM(EXECUTIONS_Delta), 0, 1, SUM(EXECUTIONS_Delta)) Rows_Processed_PER_EXECUTE,
                 SUM(ClWait_Delta)/1000000          Cluster_Wait_Time_Secs,
                 SUM(ApWait_Delta)/1000000          Application_Wait_Time_secs,
                 SUM(CCWait_Delta)/1000000          Concurrency_Wait_Time_secs,
                 SUM(IOWait_Delta)/1000000          User_IO_Wait_Time_secs,
                 SUM(PLSExec_Time_Delta)/1000000    PLSQL_Exec_Time_secs,
                 MIN(ss.Begin_Interval_Time)        First_Occurrence,
                 MAX(ss.End_Interval_Time)          Last_Occurrence,
                 MIN(snaps.Min_Sample_Time)         Min_Sample_Time,
                 MAX(snaps.Max_Sample_Time)         Max_Sample_Time,
                 MAX(s.Module) KEEP (DENSE_RANK LAST ORDER BY s.Snap_ID) Last_Module,
                 MAX(s.Action) KEEP (DENSE_RANK LAST ORDER BY s.Snap_ID) Last_Action,
                 MIN(snaps.Start_Snap_ID)           Min_Snap_ID,                /* evtl. ueber mehrere Instances hinweg */
                 MAX(snaps.End_Snap_ID)             Max_Snap_ID,                /* evtl. ueber mehrere Instances hinweg */
                 MIN(s.Parsing_Schema_Name)         Min_Parsing_Schema_Name,
                 COUNT(DISTINCT Parsing_Schema_Name) Parsing_Schema_Count,      /* muss eindeutig sein */
                 COUNT(*)                           Hit_Count,
                 MAX(s.SQL_Profile)                 SQL_Profile,                /* Eines der evt. benutzten Profiles */
                 MAX(s.Force_Matching_Signature)    Force_Matching_Signature
         FROM   Snaps
          JOIN   DBA_Hist_SQLStat s ON s.DBID = Snaps.DBID AND s.Instance_Number = Snaps.Instance_Number AND s.Snap_ID BETWEEN Snaps.Start_Snap_ID AND Snaps.End_Snap_ID
          JOIN   DBA_Hist_Snapshot ss ON ss.DBID = s.DBID AND ss.Instance_Number = s.Instance_Number AND ss.Snap_ID = s.Snap_ID
          LEFT OUTER JOIN DBA_Hist_SQL_Plan p ON p.DBID = s.DBID AND p.SQL_ID = s.SQL_ID AND p.Plan_Hash_Value = s.Plan_Hash_Value AND p.ID = 1   /* first record of plan */
          WHERE  s.SQL_ID = ?
          #{'AND s.Parsing_Schema_Name = ?' if @parsing_schema_name}
          ",
                                @sql_id, @sql_id, @time_selection_start, @time_selection_start, @time_selection_end, @time_selection_end, @dbid].
              concat(@instance ? [@instance] : []).
              concat([@sql_id]).concat(@parsing_schema_name ? [@parsing_schema_name] : [])

    if @sql.parsing_schema_count > 1
      list_sql_area_historic                                                    # auf Auswahl eines konkreten Parsing Schema verzweigen
      return
    end

    if @sql.hit_count == 0 && @parsing_schema_name                              # Keine SQL-Statistik getroffen
      params[:parsing_schema_name] = nil
      list_sql_detail_historic                                                  # noch einmal über alle parsing schema names versuchen
      return
    end

    # Count-Defaults if not directly selected
    @binds_count                = 0
    @sql_monitor_reports_count  = 0

    if  @sql.hit_count > 0
      @binds_count = sql_select_one ["\
        SELECT COUNT(*)
        FROM   DBA_Hist_SQLBind b
        WHERE  DBID            = ?
        AND    SQL_ID          = ?
        AND    (Snap_ID, Instance_Number) IN (SELECT MAX(Snap_ID), MAX(Instance_Number) KEEP (DENSE_RANK LAST ORDER BY Snap_ID)
                                              FROM   DBA_Hist_SQLBind
                                              WHERE  DBID   = ?
                                              AND    SQL_ID = ?
                                              AND    Snap_ID BETWEEN ? AND ?
                                              #{'AND Instance_Number=?' if @instance}
                                             )
        ", @dbid, @sql_id, @dbid, @sql_id, @sql.min_snap_id, @sql.max_snap_id].concat(@instance ? [@instance] : [])

      @sql_monitor_reports_count = get_sql_monitor_count(@dbid, @instance, @sql_id, @time_selection_start, @time_selection_end)
    else
      add_statusbar_message "No samples found for this SQL in considered time period in #{PanoramaConnection.adjust_table_name('DBA_Hist_SQLStat')}!\nTherefore no metrics are available.\nYou may enlarge considered time period by button 'Full history' or look for SQL-statistics in current SGA."
    end

    sql_statement = sql_select_first_row(["\
       SELECT /* Panorama */ SQL_Text,
                   DBMS_SQLTUNE.SQLTEXT_TO_SIGNATURE(SQL_Text, 0) Exact_Signature,
                   DBMS_SQLTUNE.SQLTEXT_TO_SIGNATURE(SQL_Text, 1) Force_Signature
       FROM (SELECT SQL_Text FROM DBA_Hist_SQLText WHERE dbid = ? AND SQL_ID = ?
             UNION ALL SELECT SQL_FullText SQL_Text FROM gv$SQLStats WHERE SQL_ID = ?
            )
    ", @dbid, @sql_id, @sql_id])


    if sql_statement
      @sql_statement      = sql_statement.sql_text
      @exact_matching_signature = sql_statement.exact_signature   # Not available in DBA_Hist_SQLStat
      @sql.force_matching_signature = sql_statement.force_signature if @sql.force_matching_signature.nil?   # Use calculated signature if history did not hit values
    else
      @exact_matching_signature = nil
      @sql_statement      = "[No statement found in DBA_Hist_SQLText or gv$SQLStats]"
    end

    unless sql_statement                                                           # No SQL text found in history ?
      sga_exists = sql_select_first_row ["SELECT Inst_ID FROM gv$SQLArea WHERE SQL_ID=? #{" ORDER BY DECODE(Inst_ID, #{@instance}, 0, 1)" if @instance}", @sql_id] # First record in result with current instance if exists
      if sga_exists
        redirect_to url_for(:controller => :dba_sga,
                            :action     => :list_sql_detail_sql_id,
                            :params     => {instance:           sga_exists.inst_id,
                                            sql_id:             @sql_id,
                                            update_area:        params[:update_area],
                                            browser_tab_id:     @browser_tab_id,
                                            statusbar_message:  "No SQL text found in AWR-history for this SQL_ID and instance between #{@time_selection_start} and #{@time_selection_end}, but found SQL in current SGA"
                                           },
                            :method     => :post)
        return
      end
    end

    render_partial :list_sql_detail_historic
  end #list_sql_detail_historic

  def list_binds_historic
    @sql_id         = params[:sql_id]
    @instance       = prepare_param_instance
    @min_snap_id    = params[:min_snap_id]
    @max_snap_id    = params[:max_snap_id]
    @dbid           = prepare_param_dbid

    @binds = sql_select_all ["\
      SELECT Instance_Number, Name, Position,
             MAX(DataType_String)  KEEP (DENSE_RANK LAST ORDER BY Snap_ID) DataType_String, COUNT(DISTINCT DataType_String) DataType_String_Cnt,
             MAX(Last_Captured)    KEEP (DENSE_RANK LAST ORDER BY Snap_ID) Last_Captured,
             MAX(Value_String_i)   KEEP (DENSE_RANK LAST ORDER BY Snap_ID) Value_String,    COUNT(DISTINCT Value_String_i)  Value_String_Cnt,
             MAX(Character_Set)    KEEP (DENSE_RANK LAST ORDER BY Snap_ID) Character_Set,   COUNT(DISTINCT Character_Set)   Character_Set_Cnt,
             MAX(Precision)        KEEP (DENSE_RANK LAST ORDER BY Snap_ID) Precision,       COUNT(DISTINCT Precision)       Precision_Cnt,
             MAX(Scale)            KEEP (DENSE_RANK LAST ORDER BY Snap_ID) Scale,           COUNT(DISTINCT Scale)           Scale_Cnt,
             MAX(Max_Length)       KEEP (DENSE_RANK LAST ORDER BY Snap_ID) Max_Length,      COUNT(DISTINCT Max_Length)      Max_Length_Cnt,
             COUNT(*) Samples
      FROM   (SELECT b.*,
                     CASE DataType_String
                       WHEN 'TIMESTAMP' THEN TO_CHAR(ANYDATA.AccessTimestamp(Value_AnyData), '#{sql_datetime_minute_mask}')
                       WHEN 'DATE'      THEN TO_CHAR(TO_DATE(Value_String, 'MM/DD/YYYY HH24:MI:SS'), '#{sql_datetime_second_mask}')
                     ELSE Value_String END Value_String_i,
                     NLS_CHARSET_NAME(Character_SID) Character_Set
              FROM   DBA_Hist_SQLBind b
              WHERE  DBID   = ?
              AND    SQL_ID = ?
              AND    Snap_ID BETWEEN ? AND ?
              #{'AND Instance_Number=?' if @instance}
             )
      GROUP BY Instance_Number, Name, Position
      ORDER BY Instance_Number, Name, Position", @dbid, @sql_id, @min_snap_id, @max_snap_id].concat(@instance ? [@instance] : [])

    render_partial
  end

  def list_bind_samples_historic
    @instance    = prepare_param_instance         # optional
    @sql_id      = params[:sql_id]
    @position    = params[:position]
    @min_snap_id = params[:min_snap_id]
    @max_snap_id = params[:max_snap_id]
    @dbid        = prepare_param_dbid

    @binds = sql_select_iterator ["\
        SELECT /* Panorama-Tool Ramm */ b.Name, b.DataType_String, b.Last_Captured,
               CASE b.DataType_String
                 WHEN 'TIMESTAMP' THEN TO_CHAR(ANYDATA.AccessTimestamp(b.Value_AnyData), '#{sql_datetime_minute_mask}')
               ELSE b.Value_String END Value_String,
               NLS_CHARSET_NAME(b.Character_SID) Character_Set, b.Precision, b.Scale, b.Max_Length,
               ss.End_Interval_Time,
               peek.Parse_Time, peek.phv Plan_Hash_Value,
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
        FROM   DBA_Hist_SQLBind b
        JOIN   DBA_Hist_Snapshot ss ON ss.DBID = b.DBID AND ss.Snap_ID = b.Snap_ID AND ss.Instance_Number = b.Instance_Number
        -- needed to get all used plan hash values for this SQL_ID, because DBA_Hist_SQLBind does not contain plan_hash_value
        JOIN   DBA_Hist_SQLStat s ON s.Instance_Number = b.Instance_Number AND s.DBID = b.DBID AND s.Snap_ID = b.Snap_ID AND s.SQL_ID = b.SQL_ID
        -- Naming phv as Plan_Hash_Value raises ORA-00918 'column ambiguously defined' in case of a join with DBA_Hist_SQLBind, so we use an alias
        LEFT OUTER JOIN   (SELECT p.DBID, p.SQL_ID, p.Plan_Hash_Value, p.TimeStamp Parse_Time, p.Plan_Hash_Value phv, peek.Pos, peek.dty, peek.val
                           FROM   DBA_Hist_SQL_Plan p,
                                  XMLTABLE('/other_xml/peeked_binds/bind'
                                   PASSING XMLTYPE(p.other_xml)
                                   COLUMNS pos NUMBER         PATH '@pos',
                                           nam VARCHAR2(128)  PATH '@nam',
                                           dty NUMBER         PATH '@dty',
                                           val VARCHAR2(4000) PATH '.') peek
                           WHERE   p.Other_XML IS NOT NULL
                          ) peek ON peek.DBID = b.DBID AND peek.SQL_ID = b.SQL_ID AND peek.Plan_Hash_Value = s.Plan_Hash_Value AND peek.Pos = b.Position
        WHERE  b.DBID            = ?
        AND    b.Instance_Number = ?
        AND    b.SQL_ID          = ?
        AND    b.Snap_ID BETWEEN ? AND ?
        AND    b.Position        = ?
        ORDER BY b.Last_Captured DESC
        ", @dbid, @instance, @sql_id, @min_snap_id, @max_snap_id, @position]

    render_partial
  end

  def list_sql_detail_historic_execution_plan_additional_info
    other_xml = prepare_param :other_xml
    @plan_additions = extract_additional_info_from_other_xml(other_xml)
    @caption_addition = " from #{PanoramaConnection.adjust_table_name('DBA_Hist_SQL_Plan')}.Other_XML"
    render_partial :list_sql_detail_execution_plan_additional_info, controller: :dba_sga
  end


  def list_sql_historic_execution_plan
    @instance    = prepare_param_instance         # optional
    @sql_id      = prepare_param      :sql_id
    @min_snap_id = prepare_param_int  :min_snap_id
    @max_snap_id = prepare_param_int  :max_snap_id
    @parsing_schema_name = params[:parsing_schema_name]   # optional, Kann '[UNKNOWN]' enthalten, dann kein Match möglich
    save_session_time_selection   # werte in session puffern
    @show_adaptive_plans = prepare_param_int :show_adaptive_plans

    where_stmt       = String.new
    ash_where_stmt   = String.new
    where_values     = []
    ash_where_values = []
    if @instance
      where_stmt     << " AND s.Instance_Number = ?"
      ash_where_stmt << " AND h.Instance_Number = ?"
      where_values     << @instance
      ash_where_values << @instance
    end
    if @parsing_schema_name
      where_stmt   << " AND NVL(s.Parsing_Schema_Name, '[UNKNOWN]') = ?"
      where_values << @parsing_schema_name
    end

    # Ermittlung der DISTINCT Pläne
    @multiplans = sql_select_all ["SELECT /*+ ORDERED INDEX(s) Panorama-Tool Ramm */
                                           s.Plan_Hash_Value, s.DBID, s.Parsing_Schema_Name,
                                           MIN(Optimizer_Env_Hash_Value) Optimizer_Env_Hash_Value,
                                           SUM(s.Elapsed_Time_Delta)/1000000 Elapsed_Time_Secs,
                                           SUM(s.Executions_Delta) Executions,
                                           SUM(s.Elapsed_Time_Delta)/DECODE(SUM(s.Executions_Delta), 0, 1, SUM(s.Executions_Delta))/1000000 Secs_Per_Execution,
                                           MIN(ss.Begin_Interval_Time) First_Occurrence,
                                           MAX(ss.End_Interval_Time)   Last_Occurrence,
                                           MIN(ss.Snap_ID)             Min_Snap_ID,
                                           MAX(ss.Snap_ID)             Max_Snap_ID
                                    FROM   DBA_Hist_SQLStat s
                                    JOIN   DBA_Hist_Snapshot ss ON ss.DBID=s.DBID AND ss.Instance_Number=s.Instance_Number AND ss.Snap_ID=s.Snap_ID
                                    JOIN   DBA_Hist_SQL_Plan p ON p.DBID = s.DBID AND p.SQL_ID = s.SQL_ID AND p.Plan_Hash_Value = s.Plan_Hash_Value AND p.ID = 1   /* first record of plan,  count only real execution plans */
                                    WHERE  s.DBID = ?
                                    AND    s.SQL_ID = ?
                                    AND    ss.End_Interval_time+#{client_tz_offset_days}   >= TO_TIMESTAMP(?, '#{sql_datetime_mask(@time_selection_start)}')
                                    AND    ss.Begin_Interval_time+#{client_tz_offset_days} <= TO_TIMESTAMP(?, '#{sql_datetime_mask(@time_selection_end)}')
                                    #{where_stmt}
                                    GROUP BY s.Plan_Hash_Value, s.DBID, s.Parsing_Schema_Name
                                    ORDER BY MIN(ss.Begin_Interval_Time)
                                   ", get_dbid, @sql_id, @time_selection_start, @time_selection_end].concat(where_values)

    raise PopupMessageException.new("No execution plan found for given SQL!") if @multiplans.empty?

    if get_db_version >= '12.1'
      display_map_records = sql_select_all ["\
        SELECT plan_hash_Value, X.*
        FROM DBA_Hist_SQL_Plan,
        XMLTABLE ( '/other_xml/display_map/row' passing XMLTYPE(other_xml ) COLUMNS
          op  NUMBER PATH '@op',    -- operation
          dis NUMBER PATH '@dis',   -- display
          par NUMBER PATH '@par',   -- parent
          prt NUMBER PATH '@prt',   -- unknown
          dep NUMBER PATH '@dep',   -- depth
          skp NUMBER PATH '@skp'    -- skip
        ) (+) AS X
        WHERE  DBID = ?
        AND    SQL_ID = ?
        AND other_xml   IS NOT NULL
        ", get_dbid, @sql_id]
    else
      display_map_records = []
    end


    all_plans = sql_select_all ["\
                         SELECT /*+ ORDERED USE_NL(p) Panorama-Tool Ramm */
                                ps.DBID, ps.Plan_Hash_Value, ps.Parsing_Schema_Name, p.Timestamp,
                                p.Operation, p.Options, p.Object_Owner, p.Object_Name, p.Object_Type, p.Object_Alias, p.QBlock_Name, p.Optimizer,
                                p.Other_Tag, p.Other_XML, p.Other, p.Search_Columns,
                                p.Depth, p.Access_Predicates, p.Filter_Predicates, p.Projection, p.temp_Space/(1024*1024) Temp_Space_MB, p.Distribution,
                                p.ID, p.Parent_ID, 0 ExecOrder,
                                p.Cost, p.CPU_Cost, p.IO_Cost, p.Cardinality, p.Bytes, p.Partition_Start, p.Partition_Stop, p.Partition_ID, p.Time,
                                NVL(t.Num_Rows, i.Num_Rows) Num_Rows,
                                NVL(t.Last_Analyzed, i.Last_analyzed) Last_Analyzed,
                                 o.Created, o.Last_DDL_Time, TO_DATE(o.Timestamp, 'YYYY-MM-DD:HH24:MI:SS') Last_Spec_TS,
                                (SELECT SUM(Bytes)/(1024*1024) FROM DBA_Segments s WHERE s.Owner=p.Object_Owner AND s.Segment_Name=p.Object_Name) MBytes,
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
                         FROM   (SELECT /*+ NO_MERGE ORDERED INDEX(s) */
                                        s.SQL_ID, s.Plan_Hash_Value, s.DBID, s.Parsing_Schema_Name
                                 FROM   DBA_Hist_SQLStat s
                                 JOIN   DBA_Hist_Snapshot ss ON ss.DBID=s.DBID AND ss.Instance_Number=s.Instance_Number AND ss.Snap_ID=s.Snap_ID
                                 WHERE  s.DBID = ?
                                 AND    s.SQL_ID = ?
                                 AND    ss.End_Interval_time+#{client_tz_offset_days}   > TO_TIMESTAMP(?, '#{sql_datetime_mask(@time_selection_start)}')
                                 AND    ss.Begin_Interval_time+#{client_tz_offset_days} < TO_TIMESTAMP(?, '#{sql_datetime_mask(@time_selection_end)}')
                                 #{where_stmt}
                                 GROUP BY s.SQL_ID, s.Plan_Hash_Value, s.DBID, s.Parsing_Schema_Name
                                ) ps
                         JOIN   DBA_Hist_SQL_Plan p ON p.DBID=ps.DBID AND p.SQL_ID=ps.SQL_ID AND p.Plan_Hash_Value=ps.Plan_Hash_Value
                         LEFT OUTER JOIN DBA_All_Tables t ON t.Owner=p.Object_Owner AND t.Table_Name=p.Object_Name -- evtl. weiter zu filtern per  NVL(p.Object_Type, 'TABLE') LIKE 'TABLE%'
                         LEFT OUTER JOIN DBA_Indexes i ON i.Owner=p.Object_Owner AND i.Index_Name=p.Object_Name -- evtl. weiter zu filtern per  p.Object_Type LIKE 'INDEX%'
                         -- Object_Type ensures that only one record is gotten from DBA_Objects even if object is partitioned
                         LEFT OUTER JOIN DBA_Objects o ON o.Owner = p.Object_Owner AND o.Object_Name = p.Object_Name AND o.Object_Type = DECODE(p.Object_Type, 'INDEX (UNIQUE)', 'INDEX', p.Object_Type)
                         ORDER BY p.ID
                       ", get_dbid, @sql_id, @time_selection_start, @time_selection_end].concat(where_values)

    # Iteration über unterschiedliche Ausführungspläne
    @multiplans.each do |mp|
      mp[:plans] = ajust_plan_records_for_adaptive(plan:                  mp,
                                                   plan_lines:            all_plans,
                                                   display_map_records:   display_map_records,
                                                   show_adaptive_plans:    @show_adaptive_plans
      )

      if get_db_version >= "11.2"     # Ab 11.2 sind ASH-Records mit Verweis auf Zeile des Ausführungsplans versehen
        ash = sql_select_all [" SELECT SQL_PLan_Line_ID,
                                       MIN(Min_Sample_Time)       Min_Sample_Time,
                                       MAX(Max_Sample_Time)       Max_Sample_Time,
                                       SUM(ASH_Time_Seconds)      Ash_Time_Seconds,
                                       SUM(CPU_Seconds)           CPU_Seconds,
                                       SUM(Waiting_Seconds)       Waiting_Seconds,
                                       SUM(Read_IO_Requests)      Read_IO_Requests,
                                       SUM(Write_IO_Requests)     Write_IO_Requests,
                                       SUM(Interconnect_IO_Bytes) Interconnect_IO_Bytes,
                                       MAX(Temp)/(1024*1024)      Max_Temp_ASH_MB,
                                       MAX(PGA)/(1024*1024)       Max_PGA_ASH_MB,
                                       MAX(PQ_Sessions)           Max_PQ_Sessions     -- max. Anzahl PQ-Slaves + Koordinator für eine konkrete Koordinator-Session
                                FROM   (
                                        SELECT /*+ PARALLEL(h,2) #{"FULL(h.ash)" if mp.max_snap_id-mp.min_snap_id > 10}*/
                                                MIN(h.Sample_Time)                Min_Sample_Time,
                                                MAX(h.Sample_Time)                Max_Sample_Time,
                                                NVL(h.SQL_PLan_Line_ID, 0)        SQL_PLan_Line_ID,   -- NULL auf den Knoten 0 des Plans zurückführen (0 wird in 11.2.0.3 nicht mit nach DBA_HAS übernommen
                                                COUNT(*) * 10                     Ash_Time_Seconds,
                                                SUM(CASE WHEN h.Session_State = 'ON CPU'  THEN 10 ELSE 0 END) CPU_Seconds,
                                                SUM(CASE WHEN h.Session_State = 'WAITING' THEN 10 ELSE 0 END) Waiting_Seconds,
                                                SUM(h.Delta_Read_IO_Requests)       Read_IO_Requests,
                                                SUM(h.Delta_Write_IO_Requests)      Write_IO_Requests,
                                                SUM(NVL(h.Delta_Read_IO_Requests,0)+NVL(h.Delta_Write_IO_Requests,0)) IO_Requests,
                                                SUM(h.Delta_Read_IO_Bytes)          Read_IO_Bytes,
                                                SUM(h.Delta_Write_IO_Bytes)         Write_IO_Bytes,
                                                SUM(h.Delta_Interconnect_IO_Bytes)  Interconnect_IO_Bytes,
                                                SUM(h.Temp_Space_Allocated)         Temp,
                                                SUM(h.PGA_Allocated)                PGA,
                                                COUNT(DISTINCT CASE WHEN h.QC_Session_ID IS NULL OR h.QC_Session_ID = h.Session_ID THEN NULL ELSE Session_ID END) PQ_Sessions   -- Anzahl unterschiedliche PQ-Slaves + Koordinator für diese Koordiantor-Session
                                         FROM   DBA_Hist_Active_Sess_History h
                                         WHERE  h.DBID = ?
                                         AND    h.Snap_ID >= ?
                                         /* Sometimes ASH Snap_ID is related to the following AWR-Snapshot instead of the current, therefore @max_snap_id+1 */
                                         AND    h.Snap_ID <= ?
                                         AND    h.SQL_ID  = ?
                                         AND    h.SQL_Plan_Hash_Value = ?
                                         AND    h.Sample_Time+#{client_tz_offset_days} >= TO_TIMESTAMP(?, '#{sql_datetime_mask(@time_selection_start)}')
                                         AND    h.Sample_Time+#{client_tz_offset_days} <= TO_TIMESTAMP(?, '#{sql_datetime_mask(@time_selection_end)}')
                                         #{ash_where_stmt}
                                         GROUP BY h.SQL_Plan_Line_ID, NVL(h.QC_Session_ID, h.Session_ID), Sample_ID   -- Alle PQ-Werte mit auf Session kumulieren
                                        )
                                GROUP BY SQL_Plan_Line_ID
                              ", mp.dbid, @min_snap_id, @max_snap_id+1, @sql_id, mp.plan_hash_value, @time_selection_start, @time_selection_end].concat(ash_where_values)

        @min_sample_time = nil
        @max_sample_time = nil
        ash_hash = {} # Umkopieren in Hash um eindeutige Zugriffe zu landen
        ash.each do |a|
          ash_hash[a.sql_plan_line_id] = a
          @min_sample_time = a.min_sample_time if @min_sample_time.nil? || a.min_sample_time < @min_sample_time
          @max_sample_time = a.max_sample_time if @max_sample_time.nil? || a.max_sample_time > @max_sample_time
        end

        # Zuordnen der ASH-Zeilen zu den korrespondierenden Plan-Zeilen
        mp[:plans].each do |p|
          a = ash_hash[p.original_id]
          if a
            a.each do |key, value|
              p[key] = value
            end
          end
          p.extend TolerantSelectHashHelper   # Erlaibt Methoden-Aufrufe auf nicht deklarierte Element mit return nil
        end

      end
      calculate_execution_order_in_plan(mp[:plans])                             # Calc. execution order by parent relationship
      hint_usage_from_other_xml(mp[:plans])                                     # Extract hint usage from other_tag
    end


    # Identität der einzelnen Zeilen prüfen und setzen
    max_plan_length = 0
    @multiplans.each do |mp|
      max_plan_length = mp[:plans].count if max_plan_length < mp[:plans].count
    end

    def plan_line_hash(line)  # Kriterium für Vergleich zweier Zeilen
      return 0 unless line
      line.id.hash + line.parent_id.hash + line.operation.hash + line.options.hash + line.object_owner.hash +
          (line.object_name && line.object_name[':TQ%'] ? "Hugo" : line.object_name).hash +
      line.other_tag.hash + line.depth.hash + line.access_predicates.hash + line.filter_predicates.hash + line.distribution.hash
    end

    (0..max_plan_length - 1).each {|row_index|
      @multiplans.each do |mp|
        mp[:plans][row_index][:plan_different] = false if mp[:plans][row_index] # Default, fall später nichts abweichendes festgestellt
      end

      test_hash = plan_line_hash(@multiplans[0][:plans][row_index])
      (1..@multiplans.count - 1).each {|mp_index|
        if plan_line_hash(@multiplans[mp_index][:plans][row_index]) != test_hash
          @multiplans.each do |mp|
            mp[:plans][row_index][:plan_different] = true if mp[:plans][row_index] # Merken differenz auf Zeilenebene
          end
        end
      }
    }

    render_partial :list_sql_detail_historic_execution_plan
  end

  def list_dbms_xplan_display_awr
    instance        = prepare_param_instance
    sql_id          = params[:sql_id]
    dbid            = prepare_param_dbid
    min_snap_id     = prepare_param_int  :min_snap_id
    max_snap_id     = prepare_param_int  :max_snap_id

    where_string = String.new
    where_values = []

    if instance
      where_string = " AND Instance_Number = ?"
      where_values << instance
    end

    plan_hash_values = sql_select_all ["SELECT DISTINCT Plan_Hash_Value
                                        FROM   DBA_Hist_SQLStat
                                        WHERE   DBID = ?
                                        AND     SQL_ID = ?
                                        AND     Snap_ID >= ?
                                        AND     Snap_ID <= ?
                                        AND     Plan_Hash_Value != 0
                                       #{where_string}
                                       ", dbid, sql_id, min_snap_id, max_snap_id].concat(where_values)
    @plans_array = []
    plan_hash_values.each do |phv|
      @plans_array << sql_select_all(["SELECT * FROM TABLE(DBMS_XPLAN.DISPLAY_AWR(?, ?, ?, 'ALL'))", sql_id, phv.plan_hash_value, dbid])
    end
    render_partial
  end

  # Anzeige aller gespeicherter Werte eines konkreten SQL
  def list_sql_history_snapshots
    @prev_update_area    = params[:update_area]
    @instance            = prepare_param_instance
    @dbid                = prepare_param_dbid
    @sql_id              = params[:sql_id]
    @parsing_schema_name = params[:parsing_schema_name]
    @parsing_schema_name = nil if @parsing_schema_name == ''
    @time_selection_start = params[:time_selection_start]
    @time_selection_end   = params[:time_selection_end]
    @groupby              = params[:groupby]

    @groupby = 'snap' if @groupby.nil? || @groupby == ''  # Default
    case @groupby.to_s
      when "snap" then        # Direkte Anzeige der Snapshots
        @begin_interval_sql = "ss.Begin_Interval_Time"
        @end_interval_sql   = "ss.End_Interval_Time"
      when "hour" then
        @begin_interval_sql = "TRUNC(ss.Begin_Interval_Time, 'HH24')"
        @end_interval_sql   = "TRUNC(ss.Begin_Interval_Time, 'HH24') + INTERVAL '1' HOUR"
      when "day" then
        @begin_interval_sql = "TRUNC(ss.Begin_Interval_Time)"
        @end_interval_sql   = "TRUNC(ss.Begin_Interval_Time) + INTERVAL '1' DAY"
      when "week" then
        @begin_interval_sql = "TRUNC(ss.Begin_Interval_Time, 'IW')"
        @end_interval_sql   = "TRUNC(ss.Begin_Interval_Time, 'IW') + INTERVAL '7' DAY"
      when "month" then
        @begin_interval_sql = "TRUNC(ss.Begin_Interval_Time, 'MM')"
        @end_interval_sql   = "TRUNC(ss.Begin_Interval_Time, 'MM') + INTERVAL '1' MONTH"
      else
        raise "Unsupported value for parameter :groupby (#{@groupby})"
    end

    if @time_selection_start == nil || @time_selection_end == nil
      alter =sql_select_first_row ["SELECT TO_CHAR(MIN(Begin_Interval_Time)+#{client_tz_offset_days}, '#{sql_datetime_minute_mask}') Time_Selection_Start,
                                           TO_CHAR(MAX(End_Interval_Time)+#{client_tz_offset_days}, '#{sql_datetime_minute_mask}') Time_Selection_End
                                    FROM    DBA_Hist_Snapshot
                                    WHERE   DBID            = ?
                                    #{' AND     Instance_Number = ?' if @instance}
                                   ", @dbid].concat(@instance ? [@instance] : [])
      @time_selection_start =alter.time_selection_start
      @time_selection_end =alter.time_selection_end
    end

    if @time_selection_start == nil || @time_selection_end == nil
      show_popup_message "No AWR snapshots found for DBID = #{@dbid} #{" and Instance = #{@instance}" if @instance}"
      return
    end


    @hist = sql_select_iterator(["\
      SELECT /* Panorama-Tool Ramm */
             #{@begin_interval_sql}             Begin_Interval_Time,
             #{@end_interval_sql}               End_Interval_Time,
             MIN(ss.Begin_Interval_Time)        First_Occurrence,
             MAX(ss.End_Interval_Time)          Last_Occurrence,
             COUNT(DISTINCT DECODE(s.Plan_Hash_Value, 0, NULL, s.Plan_Hash_Value)) Execution_Plans,
             MIN(Plan_Hash_Value)               First_Plan_Hash_Value,
             COUNT(DISTINCT s.Optimizer_Env_Hash_Value) Optimizer_Envs,
             MIN(Optimizer_Env_Hash_Value)      First_Opt_Env_Hash_Value,
             SUM(Executions_Delta)              Executions,
             SUM(Fetches_Delta)                 Fetches,
             SUM(Parse_Calls_Delta)             Parse_Calls,
             SUM(Sorts_Delta)                   Sorts,
             SUM(Loads_Delta)                   Loads,
             SUM(Elapsed_Time_Delta)/1000000    Elapsed_Time_Secs,
             SUM(ELAPSED_TIME_Delta/1000000) / DECODE(SUM(EXECUTIONS_Delta), 0, 1, SUM(EXECUTIONS_Delta)) ELAPSED_TIME_SECS_PER_EXECUTE,
             SUM(Disk_Reads_Delta)              Disk_Reads,
             SUM(DISK_READS_delta) / DECODE(SUM(EXECUTIONS_Delta), 0, 1, SUM(EXECUTIONS_Delta)) DISK_READS_PER_EXECUTE,
             SUM(Executions_Delta) / DECODE(SUM(Disk_Reads_Delta), 0, 1, SUM(Disk_Reads_Delta)) Execs_Per_Disk,
             SUM(Buffer_Gets_Delta)             Buffer_Gets,
             SUM(BUFFER_GETS_delta) / DECODE(SUM(EXECUTIONS_Delta), 0, 1, SUM(EXECUTIONS_delta)) BUFFER_GETS_PER_Exec,
             SUM(BUFFER_GETS_delta) / DECODE(SUM(Rows_Processed_Delta), 0, 1, SUM(Rows_Processed_Delta)) BUFFER_GETS_PER_Row,
             SUM(Rows_Processed_Delta)          Rows_Processed,
             SUM(Rows_Processed_Delta) / DECODE(SUM(EXECUTIONS_Delta), 0, 1, SUM(EXECUTIONS_Delta)) Rows_Processed_PER_EXECUTE,
             SUM(CPU_Time_Delta)/1000000        CPU_Time_Secs,
             SUM(ClWait_Delta)      /1000000    Cluster_Wait_Time_Secs,
             SUM(ApWait_Delta)      /1000000    Application_Wait_Time_secs,
             SUM(CCWait_Delta)      /1000000    Concurrency_Wait_Time_secs,
             SUM(IOWait_Delta)      /1000000    User_IO_Wait_Time_secs,
             SUM(PLSExec_Time_Delta)/1000000    PLSQL_Exec_Time_secs,
             CASE WHEN SUM(s.Buffer_Gets_Delta) > 0 AND SUM(s.Disk_Reads_Delta) < SUM(s.Buffer_Gets_Delta) THEN
             100 * (SUM(s.Buffer_Gets_Delta) - SUM(s.Disk_Reads_Delta)) / GREATEST(SUM(s.Buffer_Gets_Delta), 1) END Hit_Ratio,
             MIN(s.Snap_ID)                     Min_Snap_ID,
             MAX(s.Snap_ID)                     Max_Snap_ID
      FROM  (SELECT  /*+ ORDERED */ s.DBID, s.Instance_Number, NVL(StartMin, StartMax) Start_Snap_ID, NVL(EndMax, EndMin) End_Snap_ID,
                  start_s.Begin_Interval_Time Start_Time, end_s.End_Interval_Time End_Time
                  FROM    (
                           SELECT /*+ NO_MERGE */ DBID, Instance_Number,
                                  MAX(CASE WHEN Begin_Interval_time+#{client_tz_offset_days} <= TO_TIMESTAMP(?, '#{sql_datetime_mask(@time_selection_start)}') THEN Snap_ID ELSE NULL END) StartMin,
                                  MIN(CASE WHEN Begin_Interval_time+#{client_tz_offset_days} >= TO_TIMESTAMP(?, '#{sql_datetime_mask(@time_selection_start)}') THEN Snap_ID ELSE NULL END) StartMax,
                                  MAX(CASE WHEN End_Interval_time+#{client_tz_offset_days} <= TO_TIMESTAMP(?, '#{sql_datetime_mask(@time_selection_end)}') THEN Snap_ID ELSE NULL END) EndMin,
                                  MIN(CASE WHEN End_Interval_time+#{client_tz_offset_days} >= TO_TIMESTAMP(?, '#{sql_datetime_mask(@time_selection_end)}') THEN Snap_ID ELSE NULL END) EndMax
                           FROM   DBA_Hist_Snapshot
                           WHERE  DBID=? #{" AND Instance_Number = ?" if @instance}
                           GROUP BY Instance_Number, DBID
                  ) s
                  JOIN    DBA_Hist_Snapshot start_s ON start_s.DBID=s.DBID AND start_s.Instance_Number=s.Instance_Number AND start_s.Snap_ID = NVL(StartMin, StartMax)
                  JOIN    DBA_Hist_Snapshot end_s   ON end_s.DBID=s.DBID   AND end_s.Instance_Number=s.Instance_Number   AND end_s.Snap_ID = NVL(EndMax, EndMin)
                 ) snap
      JOIN   DBA_Hist_SQLStat s   ON s.DBID=snap.DBID AND s.Instance_Number=snap.Instance_Number AND s.Snap_ID BETWEEN snap.Start_Snap_ID AND snap.End_Snap_ID
      JOIN   DBA_Hist_Snapshot ss ON ss.DBID=s.DBID   AND ss.Instance_Number=s.Instance_Number   AND ss.Snap_ID = s.Snap_ID -- konkreter Snapshot des SQL
      WHERE  s.SQL_ID          = ?
      #{@parsing_schema_name ? "AND    s.Parsing_Schema_Name = ?" : ""  }
      #{@instance            ? "AND    s.Instance_Number     = ?" : ""  }
      GROUP BY #{@begin_interval_sql}, #{@end_interval_sql}
      ORDER BY #{@begin_interval_sql} DESC
      ", @time_selection_start, @time_selection_start, @time_selection_end, @time_selection_end, @dbid]
                                .concat(@instance            ? [@instance]            : [])
                                .concat([@sql_id])
                                .concat(@parsing_schema_name ? [@parsing_schema_name] : [])
                                .concat(@instance            ? [@instance]            : [])
    )

    render_partial :list_sql_history_snapshots
  end #list_sql_history_snapshots

  # Ermittlung der Treffer
  def show_using_sqls_historic
    save_session_time_selection     # Werte puffern fuer spaetere Wiederverwendung
    @instance     = prepare_param_instance
    @dbid         = prepare_param_dbid
    @object_owner = params[:ObjectOwner]
    @object_owner = nil if @object_owner == ""
    @object_name = params[:ObjectName]
    @object_type_prefix = prepare_param :object_type_prefix                     # optional LIKE-comparison with following %

    where_filter      = String.new
    with_where_filter = String.new
    where_values      = []
    with_where_values = []
    if @instance
      where_filter << " AND s.Instance_Number = ?"
      where_values << @instance
    end

    if @object_owner
      where_filter << " AND p.Object_Owner=UPPER(?)"
      with_where_filter <<  " AND i.Owner =UPPER(?)"
      where_values << @object_owner
      with_where_values << @object_owner
    end

    if @object_type_prefix
      where_filter << " AND p.Object_Type LIKE ?||'%'"
      where_values << @object_type_prefix
    end

    @sqls = sql_select_all ["
SELECT /* Panorama-Tool Ramm */
       (SELECT TO_CHAR(SUBSTR(SQL_Text,1,100)) FROM DBA_Hist_SQLText t WHERE t.DBID=sql.DBID AND t.SQL_ID=sql.SQL_ID) SQL_Text,
       sql.*
FROM (
        /* Ensure that the parent line is an table access for the table of the index */
        WITH Parent_Plan AS (SELECT /*+ NO_MERGE MATERIALIZE */ DBID, SQL_ID, Plan_Hash_Value, ID, Filter_Predicates
                             FROM DBA_Hist_SQL_Plan pp
                             WHERE pp.Operation = 'TABLE ACCESS' AND pp.Options LIKE 'BY INDEX ROWID%'
                             AND   pp.Object_Name = (SELECT i.Table_Name FROM DBA_Indexes i WHERE i.Index_Name = ? #{with_where_filter})
                            )
        SELECT p.DBID, p.SQL_ID, s.Instance_Number, Parsing_Schema_Name, p.Operation, p.Options, p.Other_Tag, p.Access_Predicates, p.Search_Columns, p.Filter_Predicates,
               pp.Filter_Predicates Parent_Filter,
               COUNT(DISTINCT s.Snap_ID)          Sample_Count,
               COUNT(DISTINCT s.Plan_Hash_Value)  Plans,
               COUNT(DISTINCT s.Instance_number)  Instance_Count,
               MIN(snap.Begin_Interval_Time)      First_Occurrence,
               MAX(snap.End_Interval_Time)        Last_Occurrence,
               SUM(Executions_Delta)              Executions,
               SUM(Fetches_Delta)                 Fetches,
               SUM(Elapsed_Time_Delta)/1000000    Elapsed_Time_Secs,
               (SUM(ELAPSED_TIME_Delta)/1000000) / DECODE(SUM(EXECUTIONS_Delta), 0, 1, SUM(EXECUTIONS_Delta)) ELAPSED_TIME_SECS_PER_EXECUTE,
               SUM(CPU_Time_Delta)/1000000        CPU_Time_Secs,
               SUM(Disk_Reads_Delta)              Disk_Reads,
                 SUM(DISK_READS_delta) / DECODE(SUM(EXECUTIONS_Delta), 0, 1, SUM(EXECUTIONS_Delta)) DISK_READS_PER_EXECUTE,
               SUM(Buffer_Gets_Delta)             Buffer_Gets,
               SUM(BUFFER_GETS_delta) / DECODE(SUM(EXECUTIONS_Delta), 0, 1, SUM(EXECUTIONS_delta)) BUFFER_GETS_PER_EXEC,
               SUM(Rows_Processed_Delta)          Rows_Processed,
               SUM(Rows_Processed_Delta) / DECODE(SUM(EXECUTIONS_Delta), 0, 1, SUM(EXECUTIONS_Delta)) Rows_Processed_PER_EXECUTE,
               SUM(Parse_Calls_Delta)             Parse_Calls,
               MIN(s.Snap_ID)                     Min_Snap_ID,
               MAX(s.Snap_ID)                     Max_Snap_ID
        FROM   DBA_Hist_SQL_Plan p
        JOIN   DBA_Hist_SQLStat s ON s.DBID = p.DBID AND s.SQL_ID = p.SQL_ID AND s.Plan_Hash_Value = p.Plan_Hash_Value
        JOIN   DBA_Hist_Snapshot snap ON snap.DBID = s.DBID AND snap.Instance_Number = s.Instance_Number AND snap.Snap_ID = s.Snap_ID
        JOIN   (
                SELECT /*+ NO_MERGE*/ DBID, Instance_Number,
                       MAX(CASE WHEN Begin_Interval_time+#{client_tz_offset_days} <= TO_TIMESTAMP(?, '#{sql_datetime_mask(@time_selection_start)}') THEN Snap_ID ELSE NULL END) StartMin,      -- Normaler Start-Schnappschuss
                       MIN(CASE WHEN Begin_Interval_time+#{client_tz_offset_days} >= TO_TIMESTAMP(?, '#{sql_datetime_mask(@time_selection_start)}') THEN Snap_ID ELSE NULL END) StartMax,      -- alternativer Start-Schnappschuss wenn StartMin=NULL
                       MAX(CASE WHEN End_Interval_time+#{client_tz_offset_days} <= TO_TIMESTAMP(?, '#{sql_datetime_mask(@time_selection_end)}') THEN Snap_ID ELSE NULL END) EndMin,          -- alternativer End-Schnappschuss, wenn EndMin=NULL
                       MIN(CASE WHEN End_Interval_time+#{client_tz_offset_days} >= TO_TIMESTAMP(?, '#{sql_datetime_mask(@time_selection_end)}') THEN Snap_ID ELSE NULL END) EndMax           -- Normaler End-Schnappschuss
                FROM   DBA_Hist_Snapshot
                WHERE  DBID = ?
                GROUP BY Instance_Number, DBID
               ) snap_limit ON snap_limit.DBID = s.DBID AND snap_limit.Instance_Number = s.Instance_Number
       /* Show the possible parent table access line of an index access */
       LEFT OUTER JOIN Parent_Plan pp ON  pp.DBID          = p.DBID
                                      AND pp.SQL_ID           = p.SQL_ID
                                      AND pp.Plan_Hash_Value  = p.Plan_Hash_Value
                                      AND pp.ID               = p.Parent_ID
                                      AND p.Operation LIKE 'INDEX%'
                                      AND (p.Options LIKE 'RANGE SCAN%' OR p.Options LIKE 'SKIP SCAN%')
        WHERE  p.Object_Name  LIKE UPPER(?) #{where_filter}
        AND    s.Snap_ID >= NVL(snap_limit.StartMin, snap_limit.StartMax)
        AND    s.Snap_ID <= NVL(snap_limit.EndMax,   snap_limit.EndMin)
        GROUP BY p.DBID, p.SQL_ID, s.Instance_Number, s.Parsing_Schema_Name, p.Operation, p.Options, p.Other_Tag, p.Access_Predicates, p.Search_Columns, p.Filter_Predicates, pp.Filter_Predicates
      ) sql
      ORDER BY sql.Elapsed_Time_Secs DESC",
                            @object_name]
                             .concat(with_where_values)
                             .concat([@time_selection_start, @time_selection_start, @time_selection_end, @time_selection_end, @dbid, @object_name])
                             .concat(where_values)

    @access_used          = @sqls.select {|s| !s.access_predicates.nil?}.count > 0
    @search_columns_used  = @sqls.select {|s| s.search_columns > 0 }.count > 0
    @parent_filter_used   = @sqls.select {|s| !s.parent_filter.nil?}.count > 0

    render_partial :list_sql_area_historic

  end

  # Anzeigen der gefundenen Events
  def list_system_events_historic
    @instance  = prepare_param_instance
    @dbid      = prepare_param_dbid
    save_session_time_selection                  # Werte puffern fuer spaetere Wiederverwendung

    additional_where1 = String.new
    additional_where2 = String.new
    binds = [@dbid]  # 1. Bindevariable
    if @instance && @instance != 0
      additional_where1 << " AND Instance_Number = ? "
      binds << @instance
    end
    binds.concat [@time_selection_start, @time_selection_end]
    if params[:suppress_idle_waits]=='1'
      additional_where2 << " WHERE Wait_Class != 'Idle'"
    end

    @events = sql_select_iterator ["
      WITH Snaps AS (SELECT /*+ NO_MERGE MATERIALIZE */ DBID, Instance_Number, Snap_ID,
                            Min(Snap_ID) OVER (PARTITION BY DBID, Instance_Number) Min_Snap_ID,
                            MAX(Snap_ID) OVER (PARTITION BY DBID, Instance_Number) Max_Snap_ID
                     FROM   DBA_Hist_Snapshot ss
                     WHERE  DBID = ? #{additional_where1}
                     AND    Begin_Interval_Time+#{client_tz_offset_days} >= TO_TIMESTAMP(?, '#{sql_datetime_mask(@time_selection_start)}')
                     AND    Begin_Interval_Time+#{client_tz_offset_days} <= TO_TIMESTAMP(?, '#{sql_datetime_mask(@time_selection_end)}')
             ),
      All_snaps AS (SELECT /*+ NO_MERGE MATERIALIZE */ DBID, Instance_Number, Snap_ID, Min_Snap_ID, Max_Snap_ID
                    FROM   Snaps
                    UNION ALL
                    SELECT DBID, Instance_Number, MIN(Snap_ID-1) Snap_ID, /* Vorgänger des ersten mit auswerten für Differenz per LAG */
                           MIN(Min_Snap_ID) Min_Snap_ID,  MAX(Max_Snap_ID) Max_Snap_ID
                    FROM   Snaps
                    GROUP BY DBID, Instance_Number
                   )
      SELECT /* Panorama-Tool Ramm */ *
      FROM   (
              SELECT DBID, Instance_Number, Event_ID, MIN(Event_Name) Event_Name, MIN(Wait_Class) Wait_Class,
                     COUNT(*)                           Snapshots,
                     SUM(Waits)                         Waits,
                     SUM(Timeouts)                      Timeouts,
                     SUM(Time_Waited_Micro)/1000000     Time_Waited_Secs,
                     #{"\
                     SUM(Waits_FG)                      Waits_FG,
                     SUM(Timeouts_FG)                   Timeouts_FG,
                     SUM(Time_Waited_Micro_FG)/1000000  Time_Waited_Secs_FG,
                     " if get_db_version >= "11.1"}
                     MIN(Min_Snap_ID) Min_Snap_ID, MAX(Max_Snap_ID) Max_Snap_ID
              FROM   (
                      SELECT ev.DBID, ev.Instance_Number, ev.Snap_ID, ev.Event_Id, ss.Min_Snap_ID, ss.Max_Snap_ID,
                             ev.Event_Name, ev.Wait_Class,
                             Total_Waits        - LAG(Total_Waits,        1, Total_Waits)       OVER (PARTITION BY ev.Instance_Number, ev.Event_ID ORDER BY ev.Snap_ID) Waits,
                             Total_Timeouts     - LAG(Total_Timeouts,     1, Total_Timeouts)    OVER (PARTITION BY ev.Instance_Number, ev.Event_ID ORDER BY ev.Snap_ID) Timeouts,
                             Time_Waited_Micro  - LAG(Time_Waited_Micro,  1, Time_Waited_Micro) OVER (PARTITION BY ev.Instance_Number, ev.Event_ID ORDER BY ev.Snap_ID) Time_Waited_Micro
                             #{ "\
                             ,Total_Waits_FG        - LAG(Total_Waits_FG,        1, Total_Waits_FG)       OVER (PARTITION BY ev.Instance_Number, ev.Event_ID ORDER BY ev.Snap_ID) Waits_FG
                             ,Total_Timeouts_FG     - LAG(Total_Timeouts_FG,     1, Total_Timeouts_FG)    OVER (PARTITION BY ev.Instance_Number, ev.Event_ID ORDER BY ev.Snap_ID) Timeouts_FG
                             ,Time_Waited_Micro_FG  - LAG(Time_Waited_Micro_FG,  1, Time_Waited_Micro_FG) OVER (PARTITION BY ev.Instance_Number, ev.Event_ID ORDER BY ev.Snap_ID) Time_Waited_Micro_FG
                             " if get_db_version >= "11.1"
                             }
                      FROM   All_Snaps ss
                      JOIN   DBA_Hist_System_Event ev ON ev.DBID = ss.DBID AND ev.Instance_Number = ss.Instance_Number AND ev.Snap_ID = ss.Snap_ID
                    ) hist
              WHERE  hist.Waits >= 0    /* Ersten Snap nach Reboot ausblenden */
              AND    hist.Snap_ID >= hist.Min_Snap_ID  /* Vorgaenger des ersten Snap fuer LAG wieder ausblenden */
              GROUP BY DBID, Instance_Number, Event_ID
             ) hist
      #{additional_where2}
      ORDER BY Time_waited_Secs DESC"].concat(binds)

    render_partial
  end

  # Anzeigen der Snapshots zum Event
  def list_system_events_historic_detail
    @instance  = prepare_param_instance
    @dbid      = prepare_param_dbid
    @event_id  = params[:event_id].to_i
    @event_name= params[:event_name]
    save_session_time_selection
    @min_snap_id = params[:min_snap_id].to_i
    @max_snap_id = params[:max_snap_id].to_i

    @snaps = sql_select_iterator ["
      SELECT /* Panorama-Tool Ramm */ snap.Begin_Interval_Time,
             Waits,
             Timeouts,
             Time_Waited_Micro/1000000 Time_Waited_Secs
             #{ "\
             , Waits_FG
             , Timeouts_FG
             , Time_Waited_Micro_FG/1000000 Time_Waited_Secs_FG" if get_db_version >= "11.1"}
      FROM   (
              SELECT Snap_ID,
                     Total_Waits        - LAG(Total_Waits,        1, Total_Waits)       OVER (PARTITION BY Event_ID ORDER BY Snap_ID) Waits,
                     Total_Timeouts     - LAG(Total_Timeouts,     1, Total_Timeouts)    OVER (PARTITION BY Event_ID ORDER BY Snap_ID) Timeouts,
                     Time_Waited_Micro  - LAG(Time_Waited_Micro,  1, Time_Waited_Micro) OVER (PARTITION BY Event_ID ORDER BY Snap_ID) Time_Waited_Micro
                     #{ "\
                     ,Total_Waits_FG        - LAG(Total_Waits_FG,        1, Total_Waits_FG)       OVER (PARTITION BY Event_ID ORDER BY Snap_ID) Waits_FG
                     ,Total_Timeouts_FG     - LAG(Total_Timeouts_FG,     1, Total_Timeouts_FG)    OVER (PARTITION BY Event_ID ORDER BY Snap_ID) Timeouts_FG
                     ,Time_Waited_Micro_FG  - LAG(Time_Waited_Micro_FG,  1, Time_Waited_Micro_FG) OVER (PARTITION BY Event_ID ORDER BY Snap_ID) Time_Waited_Micro_FG
                     " if get_db_version >= "11.1"
                     }
              FROM   DBA_Hist_System_Event
              WHERE DBID = ?
              AND   Instance_Number = ?
              AND   Event_ID = ?
              AND   Snap_ID BETWEEN ?-1 AND ? /* Vorgänger des ersten mit auswerten für Differenz per LAG */
             ) hist
      JOIN   DBA_Hist_Snapshot snap ON (snap.DBID = ? AND snap.Instance_Number = ? AND snap.Snap_ID = hist.Snap_ID)
      WHERE  hist.Waits >= 0    /* Ersten Snap nach Reboot ausblenden */
      AND    hist.Snap_ID BETWEEN ? AND ?
      ORDER BY hist.Snap_ID",
      @dbid, @instance, @event_id, @min_snap_id, @max_snap_id,
      @dbid, @instance, @min_snap_id, @max_snap_id ]

    render_partial
  end


  # Auswahl-Dialog
  def show_system_statistics_historic
    @statclasses = [{:bit=> nil, :name => "[All classes]"}]
    statistic_classes.each do |s|
      @statclasses << s
    end

    @statclasses.each do |s|
      s.extend SelectHashHelper
    end

    render_partial
  end

  # Anzeige Snapshots aus DBA_Hist_Sysstat
  def list_system_statistics_historic
    @instance  = prepare_param_instance
    @stat_class_bit = params[:stat_class][:bit]    # Bit-wert fuer Test auf Statistic-Klasse
    @stat_class_bit = nil if @stat_class_bit == ""

    save_session_time_selection                   # Werte puffern fuer spaetere Wiederverwendung

    list_system_statistics_historic_sum if params[:sum]
    list_system_statistics_historic_full if params[:full]
  end

  def list_system_statistics_historic_full
    ts_code = case params[:verdichtung][:tag]
              when 'AWR'  then awr_snapshot_ts_round('ss.Begin_Interval_Time')
              when 'HH24' then "TRUNC(ss.Begin_Interval_Time, 'HH24')"
              when 'DD'   then "TRUNC(ss.Begin_Interval_Time, 'DD')"
              else raise "Unsupported value for parameter :verdichtung (#{params[:verdichtung][:tag]})"
              end


    additional_where = String.new
    binds = [prepare_param_dbid]  # 1. Bindevariablen
    if @instance
      additional_where << " AND   Instance_Number = ? "
      binds << @instance
    end
    binds.concat [@time_selection_start, @time_selection_end]

    single_stats = sql_select_iterator ["
      WITH Snaps AS (SELECT /*+ NO_MERGE MATERIALIZE */ DBID, Instance_Number, Snap_ID, Begin_Interval_Time, End_Interval_Time,
                            Min(Snap_ID) OVER (PARTITION BY DBID, Instance_Number) Min_Snap_ID,
                            MAX(Snap_ID) OVER (PARTITION BY DBID, Instance_Number) Max_Snap_ID
                     FROM   DBA_Hist_Snapshot ss
                     WHERE  DBID = ? #{additional_where}
                     AND    Begin_Interval_Time+#{client_tz_offset_days} >= TO_TIMESTAMP(?, '#{sql_datetime_mask(@time_selection_start)}')
                     AND    Begin_Interval_Time+#{client_tz_offset_days} <= TO_TIMESTAMP(?, '#{sql_datetime_mask(@time_selection_end)}')
             ),
      All_snaps AS (SELECT /*+ NO_MERGE MATERIALIZE */ DBID, Instance_Number, Snap_ID, Min_Snap_ID, Max_Snap_ID, Begin_Interval_Time, End_Interval_Time
                    FROM   Snaps
                    UNION ALL
                    SELECT DBID, Instance_Number, MIN(Snap_ID-1) Snap_ID, /* Vorgänger des ersten mit auswerten für Differenz per LAG */
                           MIN(Min_Snap_ID) Min_Snap_ID,  MAX(Max_Snap_ID) Max_Snap_ID, MIN(Begin_Interval_time), MAX(End_Interval_Time)
                    FROM   Snaps
                    GROUP BY DBID, Instance_Number
                   )
      SELECT /* Panorama-Tool Ramm */ Rounded_Begin_Interval_Time, MIN(Begin_Interval_Time) Min_Begin_Interval_Time, MAX(End_Interval_Time) Max_End_Interval_Time,
             hist.Stat_ID, SUM(hist.Value) Value
      FROM   (
              SELECT /*+ NO_MERGE */ #{ts_code} Rounded_Begin_Interval_Time,
                     ss.DBID, ss.Begin_Interval_Time, ss.End_Interval_Time, st.Instance_Number, st.Snap_ID, st.Stat_Id, ss.Min_Snap_ID,
                     Value - LAG(Value, 1, Value) OVER (PARTITION BY st.Instance_Number, st.Stat_ID ORDER BY st.Snap_ID) Value
              FROM   All_Snaps ss
              JOIN   DBA_Hist_SysStat st ON st.DBID=ss.DBID AND st.Instance_Number=ss.Instance_Number AND st.Snap_ID = ss.Snap_ID
              #{"JOIN v$StatName sn ON sn.Stat_ID = st.Stat_ID AND BITAND(sn.Class, #{@stat_class_bit.to_i}) = #{@stat_class_bit.to_i}" if @stat_class_bit}
            ) hist
      WHERE  hist.Value >= 0    /* Ersten Snap nach Reboot ausblenden */
      AND    hist.Snap_ID >= hist.Min_Snap_ID /* Vorgaenger des ersten Snap fuer LAG wieder ausblenden */
      GROUP BY Rounded_Begin_Interval_Time, hist.Stat_ID
      ORDER BY 1, Stat_ID"].concat(binds)

    statnames = sql_select_all ["
              SELECT /* Panorama-Tool Ramm */ h.Stat_ID, h.Stat_Name, n.Class Class_ID
              FROM   DBA_Hist_Stat_Name h
              LEFT OUTER JOIN v$Statname n ON n.Name=h.Stat_Name
              WHERE  h.DBID=?
              ORDER BY n.Class, n.Statistic#", prepare_param_dbid ]


    @stats = []      # Komplettes Result
    rec = {}        # einzelner Record des Results
    columns = {}    # Verwendete Statistiken mit Value != 0
    ts = nil
    empty = true
    single_stats.each do |s|
      empty = false
      if ts != s.rounded_begin_interval_time
        @stats << rec if ts    # Wegschreiben des gebauten Records (ausser bei erstem Durchlauf)
        rec = {  # Neuer Record
                 rounded_begin_interval_time: s.rounded_begin_interval_time,
                 min_begin_interval_time:     s.min_begin_interval_time,
                 max_end_interval_time:       s.max_end_interval_time
        }
        ts = s.rounded_begin_interval_time                                          # Vergleichswert fur naechsten Record
      end
      rec[s.stat_id] = s.value if s.value != 0      # 0-Values nicht speichern
      columns[s.stat_id] = true if s.value != 0     # Statistik als verwendet kennzeichnen
    end
    @stats << rec  unless empty         # letzten Record wegschreiben, wenn Result exitierte

    column_options =
    [
      {
        caption:    "Interval",
        data:       proc{|rec| localeDateTime(rec[:rounded_begin_interval_time])},
        title:      "Start of AWR snapshot period",
        data_title: proc{|rec| "%t\nEarliest begin interval time: #{localeDateTime(rec[:min_begin_interval_time])}\nLatest end interval time: #{localeDateTime(rec[:max_end_interval_time])}"},
        plot_master_time: true
      }
    ]
    statnames.each do |sn|
      if columns[sn.stat_id]              # Statistik kommt auch im Result vor
        column_options << {
          :caption=>sn.stat_name,
          :data=>proc{|rec| fn(rec[sn.stat_id] ? rec[sn.stat_id] : 0)},
          title: "#{sn.stat_name} : class=\"#{statistic_class(sn.class_id)}\"\n\n#{statistic_desc(sn.stat_name, 'centiseconds')}",
          :align=>"right"
        }
      end
    end


    output = gen_slickgrid(@stats, column_options,
                     {:plot_area_id => "list_system_statistics_historic_plot_area",
                      :caption      => "System-Statistic from #{@time_selection_start} until #{@time_selection_end}",
                      :max_height   => 450,
                      #:div_style => "float:left; width:100%; max-height:450px; overflow:scroll;"
                     }
      )
    output << "<div id='list_system_statistics_historic_plot_area' style='float:left; width:100%;'></div>".html_safe

    respond_to do |format|
      format.html {render :html => output }
    end
  end

  def list_system_statistics_historic_sum
    additional_where = String.new
    binds = [prepare_param_dbid]  # 1. Bindevariable
    if @instance 
      additional_where << " AND   Instance_Number = ? "
      binds << @instance
    end
    binds.concat [@time_selection_start, @time_selection_end]

    @statistics = sql_select_iterator ["
      WITH Snaps AS (SELECT /*+ NO_MERGE MATERIALIZE */ DBID, Instance_Number, Snap_ID,
                            Min(Snap_ID) OVER (PARTITION BY DBID, Instance_Number) Min_Snap_ID,
                            MAX(Snap_ID) OVER (PARTITION BY DBID, Instance_Number) Max_Snap_ID
                     FROM   DBA_Hist_Snapshot ss
                     WHERE  DBID = ? #{additional_where}
                     AND    Begin_Interval_Time+#{client_tz_offset_days} >= TO_TIMESTAMP(?, '#{sql_datetime_mask(@time_selection_start)}')
                     AND    Begin_Interval_Time+#{client_tz_offset_days} <= TO_TIMESTAMP(?, '#{sql_datetime_mask(@time_selection_end)}')
             ),
      All_snaps AS (SELECT /*+ NO_MERGE MATERIALIZE */ DBID, Instance_Number, Snap_ID, Min_Snap_ID, Max_Snap_ID
                    FROM   Snaps
                    UNION ALL
                    SELECT DBID, Instance_Number, MIN(Snap_ID-1) Snap_ID, /* Vorgänger des ersten mit auswerten für Differenz per LAG */
                           MIN(Min_Snap_ID) Min_Snap_ID,  MAX(Max_Snap_ID) Max_Snap_ID
                    FROM   Snaps
                    GROUP BY DBID, Instance_Number
                   )
      SELECT /* Panorama-Tool Ramm */ name.Stat_Name, hist.Instance_Number, hist.Stat_ID, hist.Value, Min_Snap_ID, Max_Snap_ID, sn.Class Class_ID, hist.Snapshots
      FROM   (
              SELECT /*+ NO_MERGE*/ DBID, Instance_Number, Stat_ID,
                     SUM(Value) Value, MIN(Min_Snap_ID) Min_Snap_ID, MAX(Max_Snap_ID) Max_Snap_ID, COUNT(DISTINCT hist.Snap_ID) Snapshots
              FROM   (
                      SELECT /*+ NO_MERGE*/ st.DBID, st.Instance_Number, st.Snap_ID, st.Stat_Id, ss.Min_Snap_ID, ss.Max_Snap_ID,
                             Value - LAG(Value, 1, Value) OVER (PARTITION BY st.Instance_Number, st.Stat_ID ORDER BY st.Snap_ID) Value
                      FROM   All_Snaps ss
                      JOIN   (SELECT /*+ NO_MERGE */ DBID, Instance_Number, Snap_ID, Stat_ID, Value
                              FROM   DBA_Hist_SysStat
                              WHERE  Snap_ID >= (SELECT Min(Snap_ID) FROM All_Snaps) /* Ensure filter on Snap_ID works directly at table scan */
                              AND    Snap_ID <= (SELECT Max(Snap_ID) FROM All_Snaps)
                             ) st ON st.DBID=ss.DBID AND st.Instance_Number=ss.Instance_Number AND st.Snap_ID = ss.Snap_ID
                      #{"JOIN v$StatName sn ON sn.Stat_ID = st.Stat_ID AND BITAND(sn.Class, #{@stat_class_bit.to_i}) = #{@stat_class_bit.to_i}" if @stat_class_bit}
                    ) hist
              WHERE  hist.Value >= 0    /* Ersten Snap nach Reboot ausblenden */
              AND    hist.Snap_ID >= hist.Min_Snap_ID /* Vorgaenger des ersten Snap fuer LAG wieder ausblenden */
              GROUP BY DBID, Instance_Number, Stat_ID
             ) hist
      JOIN   DBA_Hist_Stat_Name name ON name.DBID=hist.DBID AND name.Stat_ID = hist.Stat_ID
      LEFT OUTER JOIN v$StatName sn ON sn.Stat_ID = hist.Stat_ID
      ORDER BY Value DESC"].concat(binds)

    render_partial :list_system_statistics_historic_sum
  end

  def list_system_statistics_historic_detail
    @instance  = prepare_param_instance
    @dbid      = prepare_param_dbid
    @stat_id   = params[:stat_id].to_i
    @stat_name = params[:stat_name]
    save_session_time_selection
    @min_snap_id = params[:min_snap_id].to_i
    @max_snap_id = params[:max_snap_id].to_i

    @snaps = sql_select_iterator ["
      SELECT /* Panorama-Tool Ramm */ snap.Begin_Interval_Time, snap.End_Interval_Time, Value
      FROM   (
              SELECT Snap_ID,
                     Value - LAG(Value, 1, Value) OVER (PARTITION BY Stat_ID ORDER BY Snap_ID) Value
              FROM   DBA_Hist_SysStat
              WHERE DBID = ?
              AND   Instance_Number = ?
              AND   Stat_ID = ?
              AND   Snap_ID BETWEEN ?-1 AND ? /* Vorgänger des ersten mit auswerten für Differenz per LAG */
             ) hist
      JOIN   DBA_Hist_Snapshot snap ON (snap.DBID = ? AND snap.Instance_Number = ? AND snap.Snap_ID = hist.Snap_ID)
      WHERE  hist.Value >= 0    /* Ersten Snap nach Reboot ausblenden */
      AND    hist.Snap_ID BETWEEN ? AND ?
      ORDER BY hist.Snap_ID",
      @dbid, @instance, @stat_id, @min_snap_id, @max_snap_id,
      @dbid, @instance, @min_snap_id, @max_snap_id ]

    column_options =
    [
      {:caption=>"Interval start",  :data=>proc{|rec| localeDateTime(rec.begin_interval_time)}, :title=>"Begin of interval", :plot_master_time=>true },
      {:caption=>"Interval end",    :data=>proc{|rec| localeDateTime(rec.end_interval_time)},   :title=>"End of interval" },
      {:caption=>"Value",           :data=>proc{|rec| formattedNumber(rec.value)},              :title=>"Value of statistic between start and end of considered period", :align=>"right"},
    ]

    output = gen_slickgrid(@snaps, column_options,
                     {:plot_area_id => "list_system_statistics_historic_detail_plot_area",
                      :caption      =>"System statistic \"#{@stat_name}\" instance=#{@instance} from #{@time_selection_start} until #{@time_selection_end}",
                      :max_height   => 450
                     }
      )
    output << "<div id='list_system_statistics_historic_detail_plot_area' style='float:left; width:100%;'></div>".html_safe

    respond_to do |format|
      format.html {render :html => output }
    end
  end


  def list_sysmetric_historic
    @instance  = prepare_param_instance
    @dbid      = prepare_param_dbid
    trunc_tag = params[:grouping][:tag]
    save_session_time_selection                   # Werte puffern fuer spaetere Wiederverwendung

    time_expression = "TRUNC(Begin_Time, '#{trunc_tag}')"   # Default- TRUNC
    time_expression = "Begin_Time" if trunc_tag == "SS"     # Bei Sekunden nicht weiter verdichten, sondern kleinstes Korn nehmen

    additional_where = String.new
    binds = [@dbid]  # 1. Bindevariablen
    binds.concat [@time_selection_start, @time_selection_end, @time_selection_end]
    if @instance
      additional_where << " AND   Instance_Number = ? "
      binds << @instance
    end

    case
      when params["detail"] then
        @caption_add = "SysMetric_History"
        stmt = "      WITH MinTS AS (SELECT /*+ MATERIALIZE */ Inst_ID, MIN(Begin_Time) Min_Begin_Time
                                     FROM   gv$SysMetric_History
                                     GROUP BY Inst_ID)
                      SELECT /* Panorama-Tool Ramm */
                             #{time_expression} Begin_Time,
                             Metric_ID, Metric_Name, Metric_Unit,
                             AVG(Value)                        Value,
                             MIN(Value)                        MinValue,
                             MAX(Value)                        MaxValue
                      FROM   (SELECT Begin_Time, End_Time, Instance_Number,
                                     Metric_ID, Metric_Name, Metric_Unit, Value
                              FROM   DBA_Hist_SysMetric_History h
                              JOIN   MinTS t ON t.Inst_ID = h.Instance_Number
                              WHERE  h.Begin_Time < t.Min_Begin_Time
                              AND    DBID = ?
                              AND    Group_ID = 2 -- System Metrics Long Duration
                              UNION ALL
                              SELECT Begin_Time, End_Time, Inst_ID Instance_Number,
                                     Metric_ID, Metric_Name, Metric_Unit, Value
                              FROM   gv$SysMetric_History
                              WHERE  Group_ID = 2 -- System Metrics Long Duration
                             )
                      WHERE  Begin_Time >= TO_DATE(?, '#{sql_datetime_mask(@time_selection_start)}')
                      AND    Begin_Time  < TO_DATE(?, '#{sql_datetime_mask(@time_selection_end)}') -- Hilfe fuer Index-Zugriff, größter beginn auf alle Faelle vor groesstem Ende
                      AND    End_Time   <= TO_DATE(?, '#{sql_datetime_mask(@time_selection_end)}')
                      #{additional_where}
                      GROUP BY #{time_expression} , Metric_ID, Metric_Name, Metric_Unit
                      ORDER BY 1, Metric_ID"
      when params["summary"] then
        @caption_add = "SysMetric_Summary"
        stmt = "      WITH MinTS AS (SELECT Inst_ID, MIN(Begin_Time) Min_Begin_Time
                                     FROM   gv$SysMetric_Summary
                                     GROUP BY Inst_ID)
                      SELECT /* Panorama-Tool Ramm */
                             #{time_expression} Begin_Time,
                             Metric_ID, Metric_Name, Metric_Unit,
                             AVG(Average)                      Value,
                             MIN(MinVal)                       MinValue,
                             MAX(MaxVal)                       MaxValue
                      FROM   (SELECT Begin_Time, End_Time, Instance_Number,
                                     Metric_ID, Metric_Name, Metric_Unit, Average, MinVal, MaxVal
                              FROM   DBA_Hist_SysMetric_Summary h
                              JOIN   MinTS t ON t.Inst_ID = h.Instance_Number
                              WHERE  h.Begin_Time < t.Min_Begin_Time
                              AND    DBID = ?
                              AND    Group_ID = 2 -- System Metrics Long Duration
                              UNION ALL
                              SELECT Begin_Time, End_Time, Inst_ID Instance_Number,
                                     Metric_ID, Metric_Name, Metric_Unit, Average, MinVal, MaxVal
                              FROM   gv$SysMetric_Summary
                              WHERE  Group_ID = 2 -- System Metrics Long Duration
                             )
                      WHERE  Begin_Time >= TO_DATE(?, '#{sql_datetime_mask(@time_selection_start)}')
                      AND    Begin_Time  < TO_DATE(?, '#{sql_datetime_mask(@time_selection_end)}') -- Hilfe fuer Index-Zugriff, größter beginn auf alle Faelle vor groesstem Ende
                      AND    End_Time   <= TO_DATE(?, '#{sql_datetime_mask(@time_selection_end)}')
                      #{additional_where}
                      GROUP BY #{time_expression} , Metric_ID, Metric_Name, Metric_Unit
                      ORDER BY 1, Metric_ID"
      else
        raise "Wrong button pressed"
    end


    single_stats = sql_select_iterator [stmt].concat(binds)

    @stats = []                                                                 # Komplettes Result
    record = {}                                                                 # einzelner Record des Results
    columns = {}                                                                # Verwendete Statistiken mit Value != 0
    ts = nil
    empty = true
    single_stats.each do |s|
      empty = false
      if ts != s.begin_time
        @stats << record if ts                                                  # Wegschreiben des gebauten Records (ausser bei erstem Durchlauf)
        record = {:begin_time => s.begin_time }                                 # Neuer Record
        ts = s.begin_time                                                       # Vergleichswert fur naechsten Record
      end
      record[s.metric_id] = {:value=>s.value, :minvalue=>s.minvalue, :maxvalue=>s.maxvalue } if s.value != 0    # 0-Values nicht speichern
      columns[s.metric_id] = {:metric_name=>s.metric_name, :metric_unit=>s.metric_unit} if s.value != 0   # Statistik als verwendet kennzeichnen
    end
    @stats << record  unless empty                                              # letzten Record wegschreiben, wenn Result exitierte

    @column_options =
    [
      {:caption=>"Interval",   :data=>proc{|rec| localeDateTime(rec[:begin_time]) }, :title=>"Begin of interval period", :plot_master_time=>true }
    ]
    columns.each do |key, value|
      @column_options << {:caption=>value[:metric_name], :data=>proc{|rec| formattedNumber(rec[key] ? rec[key][:value] : 0, 2) }, :title=>"#{value[:metric_name]}: #{value[:metric_unit]}", :data_title=>proc{|rec| rec[key] ? "#{value[:metric_name]}: #{value[:metric_unit]}: min.value=#{formattedNumber(rec[key][:minvalue],2)}, max.value=#{formattedNumber(rec[key][:maxvalue],2)}" : ""}, :align=>"right" }
    end

    add_statusbar_message("If connected to a PDB: You need to be connected at CDB level to evaluate system metrics!") if @stats.empty?
    render_partial
  end

  def list_system_time_model_historic
    @instance  = prepare_param_instance
    @dbid      = prepare_param_dbid
    save_session_time_selection    # Werte puffern fuer spaetere Wiederverwendung

    where_string = String.new
    where_values = []

    if @instance
      where_string << " AND Instance_Number = ? "
      where_values << @instance
    end

    @min_snap_id, @max_snap_id = get_min_max_snapshot(@instance, @time_selection_start, @time_selection_end, @dbid)

    result = sql_select_iterator ["
      SELECT  #{awr_snapshot_ts_round('snap.Begin_Interval_Time')} Rounded_Begin_Interval_Time,
              snap.Begin_Interval_Time, snap.End_Interval_Time,
              hist.Stat_ID, hist.Stat_Name, hist.Value#{get_db_version >='12.1' ? ", hist.Con_ID": ", NULL Con_ID"}
      FROM   (
              SELECT Snap_ID, Instance_Number, Stat_ID, Stat_Name,
                     Value - LAG(Value, 1, Value) OVER (PARTITION BY Instance_Number, Stat_ID#{", Con_ID" if get_db_version >='12.1'} ORDER BY Snap_ID) Value
                      #{", Con_ID" if get_db_version >='12.1'}
              FROM   DBA_Hist_Sys_Time_Model
              WHERE DBID = ?
              #{where_string}
              AND   Snap_ID BETWEEN ?-1 AND ? /* Vorgänger des ersten mit auswerten für Differenz per LAG */
             ) hist
      JOIN   DBA_Hist_Snapshot snap ON snap.DBID = ? AND snap.Instance_Number = hist.Instance_Number AND snap.Snap_ID = hist.Snap_ID
      WHERE  hist.Value >= 0    /* Ersten Snap nach Reboot ausblenden */
      AND    hist.Snap_ID BETWEEN ? AND ?
      AND    snap.End_Interval_Time+#{client_tz_offset_days}   >= TO_TIMESTAMP(?, '#{sql_datetime_mask(@time_selection_start)}')
      AND    snap.Begin_Interval_Time+#{client_tz_offset_days} <= TO_TIMESTAMP(?, '#{sql_datetime_mask(@time_selection_end)}')
      ORDER BY hist.Snap_ID", @dbid].concat(where_values).concat([@min_snap_id, @max_snap_id, @dbid, @min_snap_id, @max_snap_id, @time_selection_start, @time_selection_end])

    result_hash = {}
    @stat_names  = {}
    result.each do |row|
      @stat_names[row.stat_name] = row.stat_id
      result_hash_key = "#{row.rounded_begin_interval_time}_#{row.con_id}"
      result_hash[result_hash_key] ||= {
        rounded_begin_interval_time:  row.rounded_begin_interval_time,
        min_begin_interval_time:      row.begin_interval_time,
        max_begin_interval_time:      row.begin_interval_time,
        min_end_interval_time:        row.end_interval_time,
        max_end_interval_time:        row.end_interval_time,
        con_id:                       row.con_id
      }.extend(SelectHashHelper)
      hash_row = result_hash[result_hash_key]
      hash_row[:min_begin_interval_time] = row.begin_interval_time if row.begin_interval_time < hash_row[:min_begin_interval_time]
      hash_row[:max_begin_interval_time] = row.begin_interval_time if row.begin_interval_time > hash_row[:max_begin_interval_time]
      hash_row[:min_end_interval_time]   = row.end_interval_time   if row.end_interval_time   < hash_row[:min_end_interval_time]
      hash_row[:max_end_interval_time]   = row.end_interval_time   if row.end_interval_time   > hash_row[:max_end_interval_time]
      hash_row[row.stat_id] = 0 unless hash_row.has_key?(row.stat_id)
      hash_row[row.stat_id] += row.value
    end
    @models = result_hash.values
    render_partial
  end

  def list_latch_statistics_historic
    @instance  = prepare_param_instance
    @dbid      = prepare_param_dbid
    save_session_time_selection    # Werte puffern fuer spaetere Wiederverwendung


    where_string  = String.new                         # Filter-Text für nachfolgendes Statement
    where_values = [@dbid, @time_selection_start, @time_selection_end]    # Filter-werte für nachfolgendes Statement
    if @instance
      where_string << " AND l.Instance_Number = ?"
      where_values << @instance
    end

    @latches = sql_select_iterator ["\
      WITH Latch AS (SELECT /*+ MATERIALIZE */ l.*
                     FROM   DBA_Hist_Latch l
                     WHERE  (DBID, Snap_ID, Instance_Number) IN (
                             SELECT DBID, Snap_ID, Instance_Number
                             FROM   DBA_Hist_Snapshot
                             WHERE  DBID = ?
                             AND    End_Interval_time  +#{client_tz_offset_days} > TO_TIMESTAMP(?, '#{sql_datetime_mask(@time_selection_start)}')
                             AND    Begin_Interval_time+#{client_tz_offset_days} < TO_TIMESTAMP(?, '#{sql_datetime_mask(@time_selection_end)}')
                             #{where_string}
                            )
                    )
      SELECT /*+ GATHER_PLAN_STATISTICS OPT_PARAM('_bloom_filter_enabled' 'false') */
             x.*,
             x.Misses*100/DECODE(x.GetsNo, 0, 1, x.GetsNo) Pct_Misses,
             x.Immediate_Misses*100/DECODE(x.Immediate_Gets, 0, 1, x.Immediate_Gets) Pct_Immediate_Misses
      FROM   (SELECT
                     l.Instance_Number,
                     l.Latch_Hash,
                     l.Latch_Name,
                     l.Level# LevelNo,
                     COUNT(*)-1                 Anzahl_Samples,         -- mitgelesenen Vorgänger-Sample der Selektion wieder abziehen
                     MIN(snap.End_Interval_Time) First_Occurrence,      -- suppress the begin time of the first sample, because it is not a real sample, but the predecessor of the first sample
                     MAX(snap.End_Interval_Time)  Last_Occurrence,
                     SUM(CASE WHEN l.Gets             > 0 THEN l.Gets             ELSE 0 END) GetsNo,
                     SUM(CASE WHEN l.Misses           > 0 THEN l.Misses           ELSE 0 END) Misses,
                     SUM(CASE WHEN l.Sleeps           > 0 THEN l.Sleeps           ELSE 0 END) Sleeps,
                     SUM(CASE WHEN l.Immediate_Gets   > 0 THEN l.Immediate_Gets   ELSE 0 END) Immediate_Gets,
                     SUM(CASE WHEN l.Immediate_Misses > 0 THEN l.Immediate_Misses ELSE 0 END) Immediate_Misses,
                     SUM(CASE WHEN l.Spin_Gets        > 0 THEN l.Spin_Gets        ELSE 0 END) Spin_Gets,
                     SUM(CASE WHEN l.Sleep1           > 0 THEN l.Sleep1           ELSE 0 END) Sleep1,
                     SUM(CASE WHEN l.Sleep2           > 0 THEN l.Sleep2           ELSE 0 END) Sleep2,
                     SUM(CASE WHEN l.Sleep3           > 0 THEN l.Sleep3           ELSE 0 END) Sleep3,
                     SUM(CASE WHEN l.Sleep4           > 0 THEN l.Sleep4           ELSE 0 END) Sleep4,
                     SUM(CASE WHEN l.Wait_Time        > 0 THEN l.Wait_Time        ELSE 0 END)/1000000 Wait_Time,
                     MIN(l.Snap_ID)+1    Min_Snap_ID,
                     MAX(l.Snap_ID)      Max_Snap_ID
              FROM   (SELECT DBID, Instance_Number, Snap_ID, Latch_Hash, Latch_Name, Level#,
                             Gets             - LAG(Gets, 1,              Gets)             OVER (PARTITION BY DBID, INSTANCE_NUMBER, LATCH_HASH ORDER BY Snap_ID) Gets,
                             Misses           - LAG(Misses, 1,            Misses)           OVER (PARTITION BY DBID, INSTANCE_NUMBER, LATCH_HASH ORDER BY Snap_ID) Misses,
                             Sleeps           - LAG(Sleeps, 1,            Sleeps)           OVER (PARTITION BY DBID, INSTANCE_NUMBER, LATCH_HASH ORDER BY Snap_ID) Sleeps,
                             Immediate_Gets   - LAG(Immediate_Gets, 1,    Immediate_Gets)   OVER (PARTITION BY DBID, INSTANCE_NUMBER, LATCH_HASH ORDER BY Snap_ID) Immediate_Gets,
                             Immediate_Misses - LAG(Immediate_Misses, 1,  Immediate_Misses) OVER (PARTITION BY DBID, INSTANCE_NUMBER, LATCH_HASH ORDER BY Snap_ID) Immediate_Misses,
                             Spin_Gets        - LAG(Spin_Gets, 1,         Spin_Gets)        OVER (PARTITION BY DBID, INSTANCE_NUMBER, LATCH_HASH ORDER BY Snap_ID) Spin_Gets,
                             Sleep1           - LAG(Sleep1, 1,            Sleep1)           OVER (PARTITION BY DBID, INSTANCE_NUMBER, LATCH_HASH ORDER BY Snap_ID) Sleep1,
                             Sleep2           - LAG(Sleep2, 1,            Sleep2)           OVER (PARTITION BY DBID, INSTANCE_NUMBER, LATCH_HASH ORDER BY Snap_ID) Sleep2,
                             Sleep3           - LAG(Sleep3, 1,            Sleep3)           OVER (PARTITION BY DBID, INSTANCE_NUMBER, LATCH_HASH ORDER BY Snap_ID) Sleep3,
                             Sleep4           - LAG(Sleep4, 1,            Sleep4)           OVER (PARTITION BY DBID, INSTANCE_NUMBER, LATCH_HASH ORDER BY Snap_ID) Sleep4,
                             Wait_Time        - LAG(Wait_Time, 1,         Wait_Time)        OVER (PARTITION BY DBID, INSTANCE_NUMBER, LATCH_HASH ORDER BY Snap_ID) Wait_Time
                      FROM   Latch
                     ) l
              JOIN   DBA_Hist_Snapshot snap ON snap.DBID = l.DBID AND snap.Instance_Number = l.Instance_Number AND snap.Snap_ID = l.Snap_ID
              GROUP BY l.Latch_Name, l.Latch_Hash, l.Level#, l.Instance_Number
             ) x
      ORDER BY x.Wait_time DESC
     "
     ].concat(where_values)

    render_partial
  end # list_latch_statistics_historic

  def list_latch_statistics_historic_details
    @instance   = prepare_param_instance
    @dbid       = prepare_param_dbid
    latch_hash  = params[:latch_hash]
    @latch_name = params[:latch_name]
    min_snap_id = params[:min_snap_id].to_i
    max_snap_id = params[:max_snap_id].to_i


    @latches = sql_select_iterator ["\
      SELECT /* Panorama-Tool Ramm */
             Begin_Interval_Time, Snap_ID,
             CASE WHEN GetsNo           < 0 THEN 0 ELSE GetsNo END GetsNo,
             CASE WHEN Misses           < 0 THEN 0 ELSE Misses END Misses,
             CASE WHEN Sleeps           < 0 THEN 0 ELSE Sleeps END Sleeps,
             CASE WHEN Immediate_Gets   < 0 THEN 0 ELSE Immediate_Gets END Immediate_Gets,
             CASE WHEN Immediate_Misses < 0 THEN 0 ELSE Immediate_Misses END Immediate_Misses,
             CASE WHEN Spin_Gets        < 0 THEN 0 ELSE Spin_Gets END Spin_Gets,
             CASE WHEN Sleep1           < 0 THEN 0 ELSE Sleep1 END Sleep1,
             CASE WHEN Sleep2           < 0 THEN 0 ELSE Sleep2 END Sleep2,
             CASE WHEN Sleep3           < 0 THEN 0 ELSE Sleep3 END Sleep3,
             CASE WHEN Sleep4           < 0 THEN 0 ELSE Sleep4 END Sleep4,
             CASE WHEN Wait_Time        < 0 THEN 0 ELSE Wait_Time END Wait_Time,
             Misses*100/DECODE(GetsNo, 0, 1, GetsNo) Pct_Misses,
             Immediate_Misses*100/DECODE(Immediate_Gets, 0, 1, Immediate_Gets) Pct_Immediate_Misses
      FROM   (SELECT
                     snap.Begin_Interval_Time,
                     l.Snap_ID,
                     l.gets             - LAG(l.gets,             1, l.gets            ) OVER (ORDER BY l.Snap_ID) GetsNo,
                     l.misses           - LAG(l.misses,           1, l.misses          ) OVER (ORDER BY l.Snap_ID) Misses,
                     l.sleeps           - LAG(l.sleeps,           1, l.sleeps          ) OVER (ORDER BY l.Snap_ID) Sleeps,
                     l.Immediate_Gets   - LAG(l.Immediate_Gets,   1, l.Immediate_Gets  ) OVER (ORDER BY l.Snap_ID) Immediate_Gets,
                     l.Immediate_Misses - LAG(l.Immediate_Misses, 1, l.Immediate_Misses) OVER (ORDER BY l.Snap_ID) Immediate_Misses,
                     l.Spin_Gets        - LAG(l.Spin_Gets,        1, l.Spin_Gets       ) OVER (ORDER BY l.Snap_ID) Spin_Gets,
                     l.Sleep1           - LAG(l.Sleep1,           1, l.Sleep1          ) OVER (ORDER BY l.Snap_ID) Sleep1,
                     l.Sleep2           - LAG(l.Sleep2,           1, l.Sleep2          ) OVER (ORDER BY l.Snap_ID) Sleep2,
                     l.Sleep3           - LAG(l.Sleep3,           1, l.Sleep3          ) OVER (ORDER BY l.Snap_ID) Sleep3,
                     l.Sleep4           - LAG(l.Sleep4,           1, l.Sleep4          ) OVER (ORDER BY l.Snap_ID) Sleep4,
                     (l.Wait_Time       - LAG(l.Wait_Time,        1, l.Wait_Time       ) OVER (ORDER BY l.Snap_ID) )/1000000 Wait_Time
              FROM   DBA_Hist_Latch l
              JOIN   DBA_Hist_Snapshot snap ON snap.DBID=l.DBID AND snap.Instance_Number=l.Instance_Number AND snap.Snap_ID=l.Snap_ID
              WHERE  l.dbid = ?
              AND    l.Instance_Number = ?
              AND    l.Snap_ID+1 >= ?         -- Letzten Sample vor Selektion mit holen, um Differenz zu erstem Sample der Selektion zu bilden
              AND    l.Snap_ID <= ?
              AND    l.Latch_Hash = ?
             )
      WHERE Snap_ID >= ?
      ORDER BY Snap_ID
     ", @dbid, @instance, min_snap_id, max_snap_id, latch_hash, min_snap_id
     ]

    render_partial :list_latch_statistics_historic_detail
  end # list_latch_statistics_historic_details


  def list_mutex_statistics_historic
    @instance  = prepare_param_instance
    save_session_time_selection    # Werte puffern fuer spaetere Wiederverwendung
    list_mutex_statistics_historic_blocker_waiter(:Blocking_Session)      if params[:Blocker]
    list_mutex_statistics_historic_blocker_waiter(:Requesting_Session)    if params[:Waiter]
    list_mutex_statistics_historic_Timeline                               if params[:Timeline]
  end

  def list_mutex_statistics_historic_blocker_waiter(groupby)
    @groupby = groupby
    @mutexes = sql_select_iterator ["\
      SELECT /* Panorama-Tool Ramm */ *
      FROM   (
              SELECT Inst_ID, Mutex_Type,  #{@groupby},
                     MIN(Sleep_Timestamp)  First_Occurrence,
                     MAX(Sleep_Timestamp)  Last_Occurrence,
                     SUM(Gets)             Gets,
                     SUM(Sleeps)           Sleeps,
                     SUM(Sleeps)/SUM(Gets) Sleep_Ratio,
                     COUNT(*)              Samples
              FROM   GV$Mutex_Sleep_History
              WHERE  Sleep_Timestamp+#{client_tz_offset_days} >= TO_TIMESTAMP(?, '#{sql_datetime_mask(@time_selection_start)}')
              AND    Sleep_Timestamp+#{client_tz_offset_days}  < TO_TIMESTAMP(?, '#{sql_datetime_mask(@time_selection_end)}')
              #{@instance ? "AND Inst_ID=#{@instance}" : ""}
              GROUP BY Inst_ID, Mutex_Type, #{@groupby}
             )
      ORDER BY Sleeps DESC", @time_selection_start, @time_selection_end]

    render_partial :list_mutex_statistics_historic_blocker_waiter
  end

  def list_mutex_statistics_historic_Timeline
    @mutexes = sql_select_iterator ["\
      SELECT /* Panorama-Tool Ramm */ TRUNC(Sleep_Timestamp, 'MI') ts,
             MIN(CAST (Sleep_Timestamp AS DATE))  MinSleepTimestamp,
             MAX(CAST (Sleep_Timestamp AS DATE))  MaxSleepTimestamp,
             SUM(Gets)             Gets,
             SUM(Sleeps)           Sleeps,
             SUM(Sleeps)/SUM(Gets) Sleep_Ratio,
             COUNT(*)              Samples
      FROM   GV$Mutex_Sleep_History
              WHERE  Sleep_Timestamp+#{client_tz_offset_days} >= TO_TIMESTAMP(?, '#{sql_datetime_mask(@time_selection_start)}')
              AND    Sleep_Timestamp+#{client_tz_offset_days}  < TO_TIMESTAMP(?, '#{sql_datetime_mask(@time_selection_end)}')
              #{@instance ? "AND Inst_ID=#{@instance}" : ""}
      GROUP BY TRUNC(Sleep_Timestamp, 'MI')
      ORDER BY TRUNC(Sleep_Timestamp, 'MI')", @time_selection_start, @time_selection_end]

    render_partial :list_mutex_statistics_historic_timeline
  end


  # Anzeige der Einzel-Records
  def list_mutex_statistics_historic_samples
    @instance  = prepare_param_instance
    @time_selection_start = params[:time_selection_start]
    @time_selection_end   = params[:time_selection_end]
    @mutex_type           = prepare_param(:mutex_type)
    @filter               = prepare_param(:filter)
    @filter_value         = prepare_param(:filter_value)

    where_string  = String.new                         # Filter-Text für nachfolgendes Statement
    where_values = [@time_selection_start, @time_selection_end]    # Filter-werte für nachfolgendes Statement
    if @instance
      where_string << " AND Inst_ID = ?"
      where_values << @instance
    end
    if @mutex_type
      where_string << " AND Mutex_Type = ?"
      where_values << @mutex_type
    end
    if @filter_value
      where_string << " AND #{@filter} = ?"
      where_values << @filter_value
    end

    @res = sql_select_all ["\
      SELECT /* Panorama-Tool Ramm */ Inst_ID, Mutex_Identifier, Sleep_Timestamp,
             Mutex_Type, Gets, Sleeps, Requesting_Session, Blocking_Session, Location, RawToHex(Mutex_Value) Mutex_Value,
             P1, RawToHex(P1Raw) P1Raw, P2, P3, P4, P5
      FROM   GV$Mutex_Sleep_History
      WHERE  CAST(Sleep_Timestamp AS DATE) + #{client_tz_offset_days} >= TO_DATE(?, '#{sql_datetime_second_mask}')
      AND    CAST(Sleep_Timestamp AS DATE) + #{client_tz_offset_days} <= TO_DATE(?, '#{sql_datetime_second_mask}')
      #{where_string}
      ORDER BY Sleep_Timestamp"].concat(where_values)

    @caption = "Samples from GV$Mutex_Sleep_History for#{" instance = '#{@instance}'" if @instance}#{", mutex-type = '#{@mutex_type}'" if @mutex_type}#{", #{@filter} = '#{@filter_value}'" if @filter_value}"
    respond_to do |format|
      format.html {render :partial=>"dragnet/list_dragnet_sql_result" }
    end
  end

  def list_enqueue_statistics_historic
    @instance  = prepare_param_instance
    @dbid      = prepare_param_dbid
    save_session_time_selection    # Werte puffern fuer spaetere Wiederverwendung


    where_string  = String.new                         # Filter-Text für nachfolgendes Statement
    where_values = [@dbid, @time_selection_start, @time_selection_end, @dbid]    # Filter-werte für nachfolgendes Statement
    if @instance
      where_string << " AND h.Instance_Number = ?"
      where_values << @instance
    end

    @enqueues = sql_select_iterator ["\
      SELECT /* Panorama-Tool Ramm */
             x.*,
             s.Req_Description
      FROM   (SELECT
                     h.Instance_Number,
                     h.Event#                   EventNo,
                     COUNT(*)-1                 Anzahl_Samples,         -- mitgelesenen Vorgänger-Sample der Selektion wieder abziehen
                     MIN(snap.First_Occurrence) First_Occurrence,       -- Pseudo-Group-Funktion, Werte in Gruppe sind alle identisch
                     MAX(snap.Last_Occurrence)  Last_Occurrence,        -- Pseudo-Group-Funktion, Werte in Gruppe sind alle identisch
                     MIN(h.EQ_Type)             EQ_Type,
                     MIN(h.Req_Reason)          Req_Reason,
                     MAX(h.Total_Req#)       KEEP (DENSE_RANK LAST ORDER BY h.Snap_ID) - MIN(h.Total_Req#)       KEEP (DENSE_RANK FIRST ORDER BY h.Snap_ID) Total_Req,
                     MAX(h.Total_Wait#)      KEEP (DENSE_RANK LAST ORDER BY h.Snap_ID) - MIN(h.Total_Wait#)      KEEP (DENSE_RANK FIRST ORDER BY h.Snap_ID) Total_Wait,
                     MAX(h.Succ_Req#)        KEEP (DENSE_RANK LAST ORDER BY h.Snap_ID) - MIN(h.Succ_Req#)        KEEP (DENSE_RANK FIRST ORDER BY h.Snap_ID) Succ_Req,
                     MAX(h.Failed_Req#)      KEEP (DENSE_RANK LAST ORDER BY h.Snap_ID) - MIN(h.Failed_Req#)      KEEP (DENSE_RANK FIRST ORDER BY h.Snap_ID) Failed_Req,
                     MAX(h.Cum_Wait_Time)    KEEP (DENSE_RANK LAST ORDER BY h.Snap_ID) - MIN(h.Cum_Wait_Time)    KEEP (DENSE_RANK FIRST ORDER BY h.Snap_ID) Cum_Wait_Time,
                     MIN(snap.Min_Snap_ID)      Min_Snap_ID,            -- Pseudo-Group-Funktion, Werte in Gruppe sind alle identisch
                     MAX(snap.Max_Snap_ID)      Max_Snap_ID             -- Pseudo-Group-Funktion, Werte in Gruppe sind alle identisch
              FROM   DBA_Hist_Enqueue_Stat h
              JOIN   (SELECT Instance_Number,
                             MIN(Snap_ID) Min_Snap_ID,
                             MAX(Snap_ID) Max_Snap_ID,
                             MIN(Begin_Interval_Time) First_Occurrence,
                             MAX(Begin_Interval_Time) Last_Occurrence
                      FROM   DBA_Hist_Snapshot
                      WHERE  DBID = ?
                      AND    Begin_Interval_time+#{client_tz_offset_days} > TO_TIMESTAMP(?, '#{sql_datetime_mask(@time_selection_start)}')
                      AND    Begin_Interval_time+#{client_tz_offset_days} < TO_TIMESTAMP(?, '#{sql_datetime_mask(@time_selection_end)}')
                      GROUP BY Instance_Number
                     ) snap ON snap.Instance_Number = h.Instance_Number
              WHERE  h.DBID = ?
              AND    h.Snap_ID+1 >= snap.Min_Snap_ID
              AND    h.Snap_ID   <= snap.Max_Snap_ID #{where_string}
              GROUP BY h.Event#, h.Instance_Number
             ) x
      LEFT OUTER JOIN (SELECT /*+ NO_MERGE */ Event#, Req_Description FROM v$Enqueue_statistics) s ON s.Event# = x.EventNo
      ORDER BY x.Cum_Wait_Time DESC
     "
     ].concat(where_values)

    render_partial
  end # list_enqueue_statistics_historic

  def list_enqueue_statistics_historic_details
    @instance   = prepare_param_instance
    @dbid       = prepare_param_dbid
    @eventno    = params[:eventno]
    @reason     = params[:reason]
    @description= params[:description]
    min_snap_id = params[:min_snap_id].to_i
    max_snap_id = params[:max_snap_id].to_i


    @enqueues = sql_select_iterator ["\
      SELECT /* Panorama-Tool Ramm */
             x.*
      FROM   (SELECT
                     snap.Begin_Interval_Time,
                     h.Snap_ID,
                     h.total_req#       - LAG(h.total_req#,       1, h.total_req#      ) OVER (ORDER BY h.Snap_ID) Total_Req,
                     h.total_wait#      - LAG(h.total_wait#,      1, h.total_wait#     ) OVER (ORDER BY h.Snap_ID) total_wait,
                     h.Succ_Req#        - LAG(h.Succ_Req#,        1, h.Succ_Req#       ) OVER (ORDER BY h.Snap_ID) Succ_Req,
                     h.Failed_Req#      - LAG(h.Failed_Req#,      1, h.Failed_Req#     ) OVER (ORDER BY h.Snap_ID) Failed_Req,
                     h.Cum_Wait_Time    - LAG(h.Cum_Wait_Time,    1, h.Cum_Wait_Time   ) OVER (ORDER BY h.Snap_ID) Cum_Wait_Time
              FROM   DBA_Hist_Enqueue_Stat h
              JOIN   DBA_Hist_Snapshot snap ON snap.DBID=h.DBID AND snap.Instance_Number=h.Instance_Number AND snap.Snap_ID=h.Snap_ID
              WHERE  h.dbid = ?
              AND    h.Instance_Number = ?
              AND    h.Snap_ID+1 >= ?         -- Letzten Sample vor Selektion mit holen, um Differenz zu erstem Sample der Selektion zu bilden
              AND    h.Snap_ID <= ?
              AND    h.Event# = ?
             ) x
      WHERE Snap_ID >= ?
      ORDER BY Snap_ID
     ", @dbid, @instance, min_snap_id, max_snap_id, @eventno, min_snap_id
     ]

    render_partial :list_enqueue_statistics_historic_detail
  end # list_enqueue_statistics_historic_details


  # Vergleich der SQL-Statements zweier Tage
  def list_compare_sql_area_historic
    @minProzDiff= params[:minProzDiff].to_i
    @tag1       = params[:tag1]
    @tag2       = params[:tag2]
    @instance   = prepare_param_instance
    @filter     = params[:filter]
    @filter = nil if @filter == ""
    @sql_id     = params[:sql_id]
    @sql_id = nil if @sql_id == ""

    # !!! Kein Filter auf DBID in diesem SQL, damit nach Abzug und Neuaufbau einer DB die Historien miteinander verglichen werden können
    where_string = " WHERE TRUNC(ss.Begin_Interval_Time)+#{client_tz_offset_days} = TO_TIMESTAMP(?, '#{sql_datetime_date_mask}') "
    where_string_global = String.new
    where_values1 = [@tag1]
    where_values2 = [@tag2]
    where_values_global = []

    if @instance
      where_string << " AND s.Instance_Number = ? "
      where_values1 << @instance
      where_values2 << @instance
    end

    if @sql_id
      where_string << " AND s.SQL_ID = ? "
      where_values1 << @sql_id
      where_values2 << @sql_id
    end

    if @filter
      where_string_global << " AND UPPER(t.SQL_Text) LIKE '%'||UPPER(?)||'%' "
      where_values_global << @filter
    end


    @diffs = sql_select_all ["\
             SELECT /*+ Panorama-Tool Ramm */
                    GREATEST(t1.Instance_Count,t2.Instance_Count) Instance_Count,
                    LEAST(t1.Min_Instance_Number, t2.Min_Instance_Number) Min_Instance_Number,
                    t1.Min_Instance_Number Min_Instance_Number_t1,
                    t2.Min_Instance_Number Min_Instance_Number_t2,
                    t1.SQL_ID, t1.Parsing_Schema_Name,
                    t.SQL_text,
                    -- Anzahl Plaene, gleiche Plaene an beiden Tagen nur als einen zaehlen, daher -1
                    t1.Execution_Plan_Count + t2.Execution_Plan_Count -
                        CASE WHEN t1.Max_Plan_Hash_Value = t2.Max_Plan_Hash_Value
                              AND t1.Execution_Plan_Count != 0
                              AND t2.Execution_Plan_Count != 0
                        THEN 1 ELSE 0 END Execution_Plan_Count,
                    t1.DBID         DBID_t1,
                    t2.DBID         DBID_t2,
                    t1.Elapsed_Time Elapsed_Time_t1,
                    t2.Elapsed_Time Elapsed_Time_t2,
                    t1.Executions   Executions_t1,
                    t2.Executions   Executions_t2,
                    t1.Elapsed_Time/t1.Executions Elapsed_Per_Exec_t1,
                    t2.Elapsed_Time/t2.Executions Elapsed_Per_Exec_t2,
                    t1.Rows_Processed Rows_Processed_t1,
                    t2.Rows_Processed Rows_Processed_t2,
                    t1.Min_Snap_ID  Min_Snap_ID_t1,
                    t1.Max_Snap_ID  Max_Snap_ID_t1,
                    t2.Min_Snap_ID  Min_Snap_ID_t2,
                    t2.Max_Snap_ID  Max_Snap_ID_t2
             FROM   (
                     SELECT COUNT(DISTINCT s.Instance_Number) Instance_Count,
                            MIN(s.Instance_Number) Min_Instance_Number,
                            s.SQL_ID, s.DBID, s.Parsing_Schema_Name,
                            MAX(s.Plan_Hash_Value) Max_Plan_Hash_Value,
                            COUNT(DISTINCT s.Plan_Hash_Value) Execution_Plan_Count,
                            SUM(s.Elapsed_Time_Delta) Elapsed_Time,
                            SUM(Executions_Delta)     Executions,
                            SUM(Rows_Processed_Delta) Rows_Processed,
                            MIN(ss.Snap_ID)           Min_Snap_ID,
                            MAX(ss.Snap_ID)           Max_Snap_ID
                     FROM   DBA_Hist_Snapshot ss 
                     JOIN   DBA_Hist_SQLStat s ON s.DBID = ss.DBID AND s.Instance_Number = ss.Instance_Number AND s.Snap_ID = ss.Snap_ID
                     #{where_string}
                     GROUP BY s.SQL_ID, s.DBID, s.Parsing_Schema_Name
                     HAVING SUM(Executions_Delta) > 0
                    ) t1
             JOIN   (
                     SELECT COUNT(DISTINCT s.Instance_Number) Instance_Count,
                            MIN(s.Instance_Number) Min_Instance_Number,
                            s.SQL_ID, s.DBID, s.Parsing_Schema_Name,
                            MAX(s.Plan_Hash_Value) Max_Plan_Hash_Value,
                            COUNT(DISTINCT s.Plan_Hash_Value) Execution_Plan_Count,
                            SUM(s.Elapsed_Time_Delta) Elapsed_Time,
                            SUM(Executions_Delta)     Executions,
                            SUM(Rows_Processed_Delta) Rows_Processed,
                            MIN(ss.Snap_ID)           Min_Snap_ID,
                            MAX(ss.Snap_ID)           Max_Snap_ID
                     FROM   DBA_Hist_Snapshot ss
                     JOIN   DBA_Hist_SQLStat s ON s.DBID = ss.DBID AND s.Instance_Number = ss.Instance_Number AND s.Snap_ID = ss.Snap_ID
                     #{where_string}
                     GROUP BY s.SQL_ID, s.DBID, s.Parsing_Schema_Name
                     HAVING SUM(Executions_Delta) > 0
                    ) t2 ON t1.SQL_ID = t2.SQL_ID AND t1.Parsing_Schema_Name = t2.Parsing_Schema_Name
             JOIN   DBA_Hist_SQLText t ON t.DBID = t1.dbID AND t.SQL_ID = t1.SQL_ID
             WHERE  (   (t2.Elapsed_time/t2.Executions)  / (t1.Elapsed_Time/t1.Executions) <  (100-?)/100
                     OR (t2.Elapsed_time/t2.Executions)  / (t1.Elapsed_Time/t1.Executions) >  100/(100-?)
                    )
             #{where_string_global}
             ORDER BY ABS(t2.Elapsed_Time/t2.Executions - t1.Elapsed_Time/t1.Executions) * t2.Executions DESC
             "].concat(where_values1).concat(where_values2).concat([@minProzDiff, @minProzDiff]).concat(where_values_global)

    render_partial
  end

  # SQL Short-Text als JSON liefern, Action wird ohne DB-Connection gestartet !!!
  def getSQL_ShortText
    if params && params[:sql_id]
      response = {:sql_short_text => get_cached_sql_shorttext_by_sql_id(params[:sql_id])}
    else
      response = {:sql_short_text => 'params[:sql_id] missing in request! Cannot read SQL details.'}
    end
    response = response.to_json
    render :json => response, :status => 200
  end

  def list_resource_limits_historic
    @instance  = prepare_param_instance
    @dbid      = prepare_param_dbid
    @resource_name = params[:resource_name]

    @limits = sql_select_all ["\
      SELECT /* Panorama-Tool Ramm */
             Rounded_End_Interval_Time            End_Interval,
             SUM(rl.Current_Utilization)          Current_Utilization,
             SUM(rl.Max_Utilization)              Max_Utilization,
             SUM(rl.Initial_Allocation)           Initial_Allocation,
             SUM(rl.Limit_Value)                  Limit_Value
      FROM   (SELECT #{awr_snapshot_ts_round('ss.End_Interval_Time')} Rounded_End_Interval_Time,
                     ss.*
              FROM   DBA_Hist_Snapshot ss
             ) ss
      JOIN   (SELECT DBID, Snap_ID, Instance_Number, Current_Utilization, Max_Utilization,
                     CASE WHEN TRIM(Initial_Allocation) = 'UNLIMITED' THEN -1 ELSE TO_NUMBER(Initial_Allocation) END Initial_Allocation,
                     CASE WHEN TRIM(Limit_Value)        = 'UNLIMITED' THEN -1 ELSE TO_NUMBER(Limit_Value)        END Limit_Value
              FROM   DBA_Hist_Resource_Limit
              WHERE  DBID           = ?
              AND    Resource_Name  = ?
              #{ @instance ? " AND Instance_Number = ?" : ''}
             ) rl ON rl.DBID=ss.DBID AND rl.Snap_ID=ss.Snap_ID AND rl.Instance_Number=ss.Instance_Number
      GROUP BY Rounded_End_Interval_Time
      ORDER BY Rounded_End_Interval_Time DESC
     ", @dbid, @resource_name].concat(@instance ? [@instance] : [])

    if @limits.length == 0
      show_popup_message("No content available in #{PanoramaConnection.adjust_table_name('DBA_Hist_Resource_Limit')} for your connection!
  For PDB please connect to database with CDB-user instead of PDB-user.")
    else
      render_partial
    end
  end

  private
  # min und max. Snap_ID für gegebenen Zeitraum und Instance (nullable)
  # get latest snapshot before period and first after period
  # @return [[Integer, Integer]] min_snap_id, max_snap_id
  def get_min_max_snapshot(instance, time_selection_start, time_selection_end, dbid)
    min_snap_id = sql_select_one ["SELECT MAX(Snap_ID)
                                   FROM   DBA_Hist_Snapshot
                                   WHERE  DBID = ?
                                   AND    End_Interval_Time+#{client_tz_offset_days} < TO_TIMESTAMP(?, '#{sql_datetime_mask(time_selection_start)}')
                                   #{' AND Instance_Number = ?' if instance}
                                  ", dbid, time_selection_start].concat(instance ? [instance] : [])
    if min_snap_id.nil?                                                      # Ersten Snap nehmen wenn keiner zum start gefunden
      min_snap_id = sql_select_one ["SELECT MIN(Snap_ID)
                                      FROM   DBA_Hist_Snapshot
                                      WHERE  DBID = ?
                                      #{' AND Instance_Number = ?' if instance}
                                     ", dbid].concat(instance ? [instance] : [])
    end

    max_snap_id = sql_select_one ["SELECT MIN(Snap_ID)
                                   FROM   DBA_Hist_Snapshot
                                   WHERE  DBID = ?
                                   AND    End_Interval_Time+#{client_tz_offset_days} > TO_TIMESTAMP(?, '#{sql_datetime_mask(time_selection_end)}')
                                   #{' AND Instance_Number = ?' if instance}
                                   ", dbid, time_selection_end].concat(instance ? [instance] : [])

    if max_snap_id.nil?                                                        # Letzten Snap nehmen wenn keiner zum Endezeitpunkt gefunden
      max_snap_id = sql_select_one ["SELECT MAX(Snap_ID)
                                     FROM   DBA_Hist_Snapshot
                                     WHERE  DBID = ?
                                    #{' AND Instance_Number = ?' if instance}
                                     ", dbid].concat(instance ? [instance] : [])

    end

    raise PopupMessageException.new("No AWR snapshots are found for your DBID = #{dbid}#{", instance = #{instance}" if instance} in #{PanoramaConnection.adjust_table_name('DBA_Hist_Snapshot')}!") if min_snap_id.nil? || max_snap_id.nil?
    raise PopupMessageException.new("Only one or less AWR snapshots found for DBID = #{dbid} in time period '#{time_selection_start}' until '#{time_selection_end}'#{", instance = #{instance}" if instance}! Table = #{PanoramaConnection.adjust_table_name('DBA_Hist_Snapshot')}, Min. Snap_ID = #{min_snap_id}, max. Snap_ID = #{max_snap_id}\nPlease use larger time period!") if min_snap_id >= max_snap_id
    return min_snap_id, max_snap_id
  end

  public

  def list_performance_hub_report
    save_session_time_selection   # werte in session puffern
    @instance  = prepare_param_instance
    @dbid      = prepare_param_dbid
    @realtime  = params[:realtime] == '1'
    @top_n     = params[:top_n].to_i


    if params[:download_oracle_com_reachable] != 'true'
      @report = "ERROR:<br/>URL https://download.oracle.com is not available for your browser instance!<br/>Cannot load content of performance hub report from this URL!"
    else
      @report = sql_select_one ["\
        SELECT DBMS_PERF.REPORT_PERFHUB(
                                 Is_RealTime            => #{@realtime ? '1' : 'NULL'},
                                 Outer_Start_Time       => TO_DATE(?, '#{sql_datetime_mask(@time_selection_start)}'),
                                 Selected_Start_Time    => TO_DATE(?, '#{sql_datetime_mask(@time_selection_start)}'),
                                 DBID                   => ?,
                                 Monitor_List_Detail    => ?,
                                 Workload_SQL_Detail    => ?,
                                 Report_Level           => 'typical',
                                 Type                   => 'ACTIVE'
                                 #{", Inst_ID           => ?" if @instance}
                                 #{", Outer_End_Time    => TO_DATE(?, '#{sql_datetime_mask(@time_selection_end)}'),
                                      Selected_End_Time => TO_DATE(?, '#{sql_datetime_mask(@time_selection_end)}')" if !@realtime}
                                )
        FROM DUAL
        ", @time_selection_start, @time_selection_start, @dbid, @top_n, @top_n]
                                   .concat(@instance ? [@instance] : [])
                                   .concat(@realtime ? [] : [@time_selection_end, @time_selection_end])
    end

    @report.gsub!(/http:/, 'https:') if request.original_url['https://']        # Request kommt mit https, dann müssen <script>-Includes auch per https abgerufen werden, sonst wird page geblockt wegen insecure content

    @report.sub!(/<head>/, "<head><title>Performance Hub Report</title>")
    respond_to do |format|
      format.html {render plain: @report }
    end
  end

  def list_awr_report_html
    save_session_time_selection   # werte in session puffern
    @instance  = prepare_param_instance
    @dbid      = prepare_param_dbid

    @min_snap_id, @max_snap_id = get_min_max_snapshot(@instance, @time_selection_start, @time_selection_end, @dbid)

    @report = sql_select_iterator ["SELECT output FROM TABLE(DBMS_WORKLOAD_REPOSITORY.AWR_REPORT_HTML(?, ?, ?, ?))",
                                   @dbid, @instance, @min_snap_id, @max_snap_id]
    res_array = []
    @report.each do |r|
      res_array << r.output
    end
    joined_result = res_array.join
    joined_result.sub!(/<head>/, "<head><title>AWR Report</title>")
    respond_to do |format|
      format.html {render plain: joined_result }
    end
  end

  def list_awr_global_report_html
    save_session_time_selection   # werte in session puffern
    @instance  = prepare_param_instance
    @dbid      = prepare_param_dbid

    @min_snap_id, @max_snap_id = get_min_max_snapshot(@instance, @time_selection_start, @time_selection_end, @dbid)

    @report = sql_select_iterator ["SELECT output FROM TABLE(DBMS_WORKLOAD_REPOSITORY.AWR_GLOBAL_REPORT_HTML(?, #{@instance ? '?' : 'CAST(NULL AS VARCHAR2(20))'}, ?, ?))",
                                   @dbid].concat(@instance ? [@instance] : []).concat([@min_snap_id, @max_snap_id])
    res_array = []
    @report.each do |r|
      res_array << r.output
    end
    joined_result = res_array.join
    joined_result.sub!(/<head>/, "<head><title>AWR Report</title>")
    respond_to do |format|
      format.html {render plain: joined_result }
    end
  end

  def list_ash_report_html
    save_session_time_selection   # werte in session puffern
    @instance  = prepare_param_instance

    @report = sql_select_iterator ["SELECT output FROM TABLE(DBMS_WORKLOAD_REPOSITORY.ASH_REPORT_HTML(?, ?,
                                                                TO_DATE(?, '#{sql_datetime_mask(@time_selection_start)}'),
                                                                TO_DATE(?, '#{sql_datetime_mask(@time_selection_end)}')
                                                            ))",
                                   get_dbid, @instance, @time_selection_start, @time_selection_end]
    res_array = []
    @report.each do |r|
      res_array << r.output
    end
    joined_result = res_array.join
    joined_result.sub!(/<head>/, "<head><title>ASH Report</title>")
    respond_to do |format|
      format.html {render plain: joined_result }
    end
  end

  def list_ash_global_report_html
    save_session_time_selection   # werte in session puffern
    @instance  = prepare_param_instance
    @dbid      = prepare_param_dbid

    @report = sql_select_iterator ["SELECT output FROM TABLE(DBMS_WORKLOAD_REPOSITORY.ASH_GLOBAL_REPORT_HTML(?, #{@instance ? '?' : 'NULL'},
                                                                TO_DATE(?, '#{sql_datetime_mask(@time_selection_start)}'),
                                                                TO_DATE(?, '#{sql_datetime_mask(@time_selection_end)}')
                                                            ))",
                                   @dbid].concat(@instance ? [@instance] : []).concat([@time_selection_start, @time_selection_end])
    res_array = []
    @report.each do |r|
      res_array << r.output
    end
    joined_result = res_array.join
    joined_result.sub!(/<head>/, "<head><title>ASH report</title>")
    respond_to do |format|
      format.html {render plain: joined_result }
    end  end


  def list_awr_sql_report_html
    save_session_time_selection   # werte in session puffern
    @instance  = prepare_param_instance
    @dbid      = prepare_param_dbid
    @sql_id    = params[:sql_id]

    @min_snap_id, @max_snap_id = get_min_max_snapshot(@instance, @time_selection_start, @time_selection_end, @dbid)

    @report = sql_select_iterator ["SELECT output FROM TABLE(DBMS_WORKLOAD_REPOSITORY.AWR_SQL_REPORT_HTML(?, ?, ?, ?, ?))",
                                   get_dbid, @instance, @min_snap_id, @max_snap_id, @sql_id]
    res_array = []
    @report.each do |r|
      res_array << r.output
    end
    joined_result = res_array.join
    joined_result.sub!(/<head>/, "<head><title>SQL Report for SQL-ID #{@sql_id}</title>")
    respond_to do |format|
      format.html {render plain: joined_result }
    end
  end

  def select_plan_hash_value_for_baseline
    @sql_id                     = params[:sql_id]
    @min_snap_id                = params[:min_snap_id]                          # only set if called from DBA_Hist_SQLStat view
    @max_snap_id                = params[:max_snap_id]                          # only set if called from DBA_Hist_SQLStat view
    @force_matching_signature   = params[:force_matching_signature]
    @exact_matching_signature   = params[:exact_matching_signature]

    where_string = String.new
    where_values = []

    if @min_snap_id
      where_string << " AND s.Snap_ID >= ?"
      where_values << @min_snap_id
    end

    if @max_snap_id
      where_string << " AND s.Snap_ID <= ?"
      where_values << @max_snap_id
    end

    @plans = sql_select_all ["SELECT s.Plan_Hash_Value,
                                    MIN(ss.Begin_Interval_Time) First_Occurrence,
                                    MAX(ss.End_Interval_Time) Last_Occurrence,
                                    SUM(s.Executions_Delta) Executions,
                                    SUM(s.Elapsed_Time_Delta)/1000000 Elapsed_Secs,
                                    SUM(s.Rows_Processed_Delta) Rows_Processed
                             FROM   DBA_Hist_SQLStat s
                             JOIN   DBA_Hist_Snapshot ss ON ss.DBID = s.DBID AND ss.Instance_Number = s.Instance_Number AND ss.Snap_ID = s.Snap_ID
                             WHERE  s.DBID   = ?
                             AND    S.SQL_ID = ?
                             #{where_string}
                             GROUP BY s.Plan_Hash_Value
                            ", get_dbid, @sql_id].concat(where_values)

    raise PopupMessageException.new("No history as source for baseline found in #{PanoramaConnection.adjust_table_name('DBA_Hist_SQLStat')} for SQL-ID = '#{@sql_id}'") if @plans.empty?
    raise PopupMessageException.new("No Plan Hash Value != 0 found  in #{PanoramaConnection.adjust_table_name('DBA_Hist_SQLStat')} for SQL-ID = '#{@sql_id}'") if @plans.count == 1 && @plans[0].plan_hash_value == 0

    if @min_snap_id && @max_snap_id && @plans.count == 1
      params[:plan_hash_value] = @plans[0].plan_hash_value
      generate_baseline_creation                                              # direct call the baseline generation
    else
      render_partial                                                          # show selection
    end
  end

  def generate_baseline_creation
    sql_id                      = params[:sql_id]
    min_snap_id                 = params[:min_snap_id].to_i
    max_snap_id                 = params[:max_snap_id].to_i
    plan_hash_value             = params[:plan_hash_value]
    force_matching_signature    = params[:force_matching_signature]
    exact_matching_signature    = params[:exact_matching_signature]

    snap_corrected_warning = ''
    if min_snap_id == max_snap_id
      min_snap_id -= 1
      snap_corrected_warning = "\n-- End snapshot ID (#{max_snap_id}) must be greater than begin snapshot ID ((#{max_snap_id}).\n-- Therefore begin snapshot ID has been adjusted to #{min_snap_id}!\n\n"
    end

    result = String.new
    result << "
-- Build SQL plan baseline for SQL-ID = '#{sql_id}', plan hash value = #{plan_hash_value}
-- Generated with Panorama at #{Time.now}
-- to create a SQL-baseline execute this PL/SQL snippet as SYSDBA in SQL*Plus
#{snap_corrected_warning}

SET SERVEROUTPUT ON;

DECLARE
  hit_count     PLS_INTEGER;
BEGIN
 -- Drop eventually existing previous baselines for this statement
  FOR Rec IN (SELECT SQL_Handle, Plan_Name FROM DBA_SQL_Plan_Baselines WHERE Signature = #{force_matching_signature})
  LOOP
    hit_count := DBMS_SPM.DROP_SQL_PLAN_BASELINE (SQL_Handle => Rec.SQL_Handle, Plan_Name => Rec.Plan_Name);
    DBMS_OUTPUT.PUT_LINE('Dropped SQL plan baseline: ' || Rec.SQL_Handle || ' / ' || Rec.Plan_Name);
  END LOOP;
END;
/
"
    result << if get_db_version < '18'
                generate_baseline_creation_before_18(sql_id, min_snap_id, max_snap_id, plan_hash_value, force_matching_signature, exact_matching_signature)
              else
                generate_baseline_creation_from_18(sql_id, min_snap_id, max_snap_id, plan_hash_value, force_matching_signature, exact_matching_signature)
              end

    result << "
-- Now set the attributes for the created baseline
DECLARE
  hit_count     PLS_INTEGER;
  sql_handle    VARCHAR2(30);
  plan_name     VARCHAR2(30);
BEGIN

  -- Get access criteria for the new created baseline based on exact- or force-signature
  SELECT SQL_Handle, Plan_Name INTO sql_handle, plan_name FROM DBA_SQL_Plan_Baselines
  WHERE  (Signature = #{force_matching_signature} OR Signature = #{exact_matching_signature})
  AND    Created > SYSDATE-0.1;

  -- Set this baseline as fixed
  hit_count := DBMS_SPM.ALTER_SQL_PLAN_BASELINE(SQL_Handle => sql_handle, Plan_Name => plan_name, Attribute_Name => 'fixed', Attribute_Value => 'YES');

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

  def show_sql_monitor_reports
    raise PopupMessageException.new("Sorry, accessing DBA_HIST_Reports requires licensing of Diagnostics and Tuning Pack") if !PackLicense.tuning_pack_licensed?
    render_partial
  end

  def list_sql_monitor_reports
    @dbid        = prepare_param_dbid
    @instance    = prepare_param_instance
    @sql_id      = params[:sql_id]    == '' ? nil : params[:sql_id]
    @sid         = params[:sid]       == '' ? nil : params[:sid]
    @serial_no    = params[:serial_no]  == '' ? nil : params[:serial_no]
    save_session_time_selection   # werte in session puffern

    where_string_hist = String.new
    where_string_sga  = String.new
    where_values = []

    if @instance
      where_string_sga  << " AND Inst_ID = ?"
      where_string_hist << " AND Instance_Number = ?"
      where_values << @instance
    end

    if @sql_id
      where_string_sga  << " AND SQL_ID = ?"
      where_string_hist << " AND Key1 = ?"
      where_values << @sql_id
    end

    if @sid
      where_string_sga  << " AND SID = ?"
      where_string_hist << " AND Session_ID = ?"
      where_values << @sid
    end

    if @serial_no
      where_string_sga  << " AND Session_Serial# = ?"
      where_string_hist << " AND Session_Serial# = ?"
      where_values << @serial_no
    end

    # at first look for gv$SQL_Monitor
    sql_stmt = "SELECT * FROM (".dup

    sql_stmt << "\
      SELECT #{get_db_version >= '12.1' ? 'Report_ID' : '0'} Report_ID,
             Inst_ID Instance_Number, SID Session_ID, Session_Serial# Session_Serial_No,
             First_Refresh_Time Period_Start_time, Last_Refresh_Time Period_End_Time, SQL_ID, SQL_Exec_ID, NULL Generation_Time,
             (Last_Refresh_Time -  First_Refresh_Time)*86400 Duration, SQL_Exec_Start, #{get_db_version >= '12.1' ? 'UserName' : "''"} UserName,
             Status,
             #{get_db_version >= '11.2' ? 'Module'  : "''"} Module,
             #{get_db_version >= '11.2' ? 'Action'  : "''"} Action,
             #{get_db_version >= '11.2' ? 'Program' : "''"} Program,
             Elapsed_Time         /1000000                    Elapsed_Time_Secs,
             CPU_Time             /1000000                    CPU_Time_Secs,
             User_IO_Wait_Time    /1000000                    User_IO_Wait_Time_Secs,
             Application_Wait_Time/1000000                    Application_Wait_Time_Secs,
             Cluster_Wait_Time    /1000000                    Cluster_Wait_Time_Secs,
             0                                                Other_Wait_Time_Secs,
             #{get_db_version >= '11.2' ? "SUBSTR(SQL_Text, 1, 60)" : "''"} SQL_Text_Substr,
             'gv$SQL_Monitor'                                 Origin
      FROM   gv$SQL_Monitor
      WHERE  (    First_Refresh_Time BETWEEN TO_DATE(?, '#{sql_datetime_mask(@time_selection_start)}') AND TO_DATE(?, '#{sql_datetime_mask(@time_selection_end)}')
              OR  Last_Refresh_Time  BETWEEN TO_DATE(?, '#{sql_datetime_mask(@time_selection_start)}') AND TO_DATE(?, '#{sql_datetime_mask(@time_selection_end)}')
             )
      AND    Process_Name = 'ora' /* Foreground process, not PQ-slave */
      #{where_string_sga}
      "

    global_where_value = [@time_selection_start, @time_selection_end, @time_selection_start, @time_selection_end].concat(where_values)

    if get_db_version >= '12.1'                                                 # look also at DBA_Hist_Reports
      sql_stmt << "\
      UNION ALL
        SELECT r.Report_ID, r.Instance_Number, r.Session_ID,
               r.Session_Serial#                                                                  Session_Serial_No,
               r.Period_Start_time, r.Period_End_Time, r.Key1 SQL_ID, TO_NUMBER(r.Key2) SQL_Exec_ID, r.Generation_Time,
               (r.Period_End_Time - r.Period_Start_Time) * 86400                                  Duration,
               TO_DATE(r.Key3, 'MM:DD:YYYY HH24:MI:SS')                                           SQL_Exec_Start,
               EXTRACTVALUE(XMLTYPE(REPORT_SUMMARY), '/report_repository_summary/sql/user')       UserName,
               EXTRACTVALUE(XMLTYPE(REPORT_SUMMARY), '/report_repository_summary/sql/status')     Status,
               EXTRACTVALUE(XMLTYPE(REPORT_SUMMARY), '/report_repository_summary/sql/module')     Module,
               EXTRACTVALUE(XMLTYPE(REPORT_SUMMARY), '/report_repository_summary/sql/action')     Action,
               EXTRACTVALUE(XMLTYPE(REPORT_SUMMARY), '/report_repository_summary/sql/program')    Program,
               EXTRACTVALUE(XMLTYPE(REPORT_SUMMARY), '/report_repository_summary/sql/stats/stat[@name=\"elapsed_time\"]')/1000000           Elapsed_Time_Secs,
               EXTRACTVALUE(XMLTYPE(REPORT_SUMMARY), '/report_repository_summary/sql/stats/stat[@name=\"cpu_time\"]')/1000000               CPU_Time_Secs,
               EXTRACTVALUE(XMLTYPE(REPORT_SUMMARY), '/report_repository_summary/sql/stats/stat[@name=\"user_io_wait_time\"]')/1000000      User_IO_Wait_Time_Secs,
               EXTRACTVALUE(XMLTYPE(REPORT_SUMMARY), '/report_repository_summary/sql/stats/stat[@name=\"application_wait_time\"]')/1000000  Application_Wait_Time_Secs,
               EXTRACTVALUE(XMLTYPE(REPORT_SUMMARY), '/report_repository_summary/sql/stats/stat[@name=\"cluster_wait_time\"]')/1000000      Cluster_Wait_Time_Secs,
               EXTRACTVALUE(XMLTYPE(REPORT_SUMMARY), '/report_repository_summary/sql/stats/stat[@name=\"other_wait_time\"]')/1000000        Other_Wait_Time_Secs,
               SUBSTR(EXTRACTVALUE(XMLTYPE(REPORT_SUMMARY), '/report_repository_summary/sql/sql_text'),1, 60)                               SQL_Text_Substr,
               'DBA_Hist_Reports'                                                                                                           Origin
        FROM   DBA_HIST_Reports r
        WHERE  DBID           = ?
        AND    Component_Name = 'sqlmonitor'
        AND    (    Period_Start_Time BETWEEN TO_DATE(?, '#{sql_datetime_mask(@time_selection_start)}') AND TO_DATE(?, '#{sql_datetime_mask(@time_selection_end)}')
                OR  Period_End_Time   BETWEEN TO_DATE(?, '#{sql_datetime_mask(@time_selection_start)}') AND TO_DATE(?, '#{sql_datetime_mask(@time_selection_end)}')
               )
        #{where_string_hist}
        "
      global_where_value.concat([@dbid, @time_selection_start, @time_selection_end, @time_selection_start, @time_selection_end]).concat(where_values)
    end

    sql_stmt << ") ORDER BY Elapsed_Time_Secs DESC NULLS LAST"

    @sql_monitor_reports = sql_select_iterator [sql_stmt].concat(global_where_value)

    render_partial
  end

  def list_awr_sql_monitor_report_html
    report_id   = prepare_param_int(:report_id)                                 # only for 'DBA_HIST_REPORTS'
    instance    = prepare_param_int(:instance)
    sid         = prepare_param_int(:sid)
    serial_no    = prepare_param_int(:serial_no)
    sql_id      = prepare_param(:sql_id)
    sql_exec_id = prepare_param_int(:sql_exec_id)
    origin      = params[:origin]
    download_oracle_com_reachable = params[:download_oracle_com_reachable] == 'true'

    if  download_oracle_com_reachable
      type = 'ACTIVE'                                                               # Active content with download from oracle
    else
      Rails.logger.error('DbaHistoryController.list_awr_sql_monitor_report_html') { "SQL Monitor report type switched from ACTIVE to HTTP because host 'download.oracle.com' is unreachable" }
      type = 'HTML'                                                             # Static content without download from oracle
    end

    if origin.upcase == 'DBA_HIST_REPORTS'
      report = sql_select_one ["SELECT DBMS_AUTO_REPORT.REPORT_REPOSITORY_DETAIL(RID => ?, TYPE => ?) FROM Dual", report_id, type]
    else
      report = sql_select_one ["SELECT DBMS_SQLTUNE.report_sql_monitor(
                                      sql_id          => ?,
                                      Session_ID      => ?,
                                      Session_Serial  => ?,
                                      SQL_Exec_ID     => ?,
                                      Inst_ID         => ?,
                                      type            => ?,
                                      report_level    => 'ALL'
                                    )
                             FROM Dual", sql_id, sid, serial_no, sql_exec_id, instance, type]
    end


    if report.nil?
      render :html => "No SQL-Monitor report found for ID=#{report_id}"
    else
      if request.original_url['https://']                                         # Request kommt mit https, dann müssen <script>-Includes auch per https abgerufen werden, sonst wird page geblockt wegen insecure content
        report.gsub!(/http:/, 'https:')
      end
      report.sub!(/<head>/, "<head><title>SQL Monitor Report for SQL-ID #{sql_id}</title>")

      respond_to do |format|
        format.html {render plain: report }
      end
    end
  end

  def list_os_statistics_historic
    save_session_time_selection   # werte in session puffern
    @instance  = prepare_param_instance

    osstats = sql_select_iterator ["\
      SELECT Rounded_Begin_Interval_Time, MIN(Begin_Interval_Time) Min_Begin_Interval_Time, MAX(End_Interval_Time) Max_End_Interval_Time, Stat_Name,
             SUM(Value) Value, MIN(Cumulative) Cumulative
      FROM   (SELECT #{awr_snapshot_ts_round('ssi.Begin_Interval_Time')} Rounded_Begin_Interval_Time,
                     ssi.Begin_Interval_Time, ssi.End_Interval_Time, REPLACE(s.Stat_Name, '_', ' ') Stat_Name, ss.Min_Snap_ID, s.Snap_ID,
                     DECODE(vs.cumulative, 'YES',
                            s.Value - LAG(s.Value, 1, s.Value) OVER (PARTITION BY s.Instance_Number, s.Stat_Name ORDER BY s.Snap_ID),
                            s.Value
                     ) Value, vs.Cumulative
              FROM   DBA_Hist_OSStat s
              JOIN   (SELECT DBID, Instance_Number, MIN(Snap_ID) Min_Snap_ID, MAX(Snap_ID) Max_Snap_ID
                      FROM   DBA_Hist_Snapshot
                      WHERE  DBID = ?
                      AND    Begin_Interval_Time >= TO_DATE(?, '#{sql_datetime_mask(@time_selection_start)}')
                      AND    End_Interval_Time    < TO_DATE(?, '#{sql_datetime_mask(@time_selection_end)}')
                      #{"AND Instance_Number = ?" if @instance}
                      GROUP BY DBID, Instance_Number
                     )ss ON ss.DBID = s.DBID AND ss.Instance_Number = s.Instance_Number
              LEFT OUTER JOIN (SELECT Stat_Name, #{get_db_version >= '11.2' ? "cumulative" : "'NO'"} Cumulative
                               FROM   v$OSStat
                              ) vs ON vs.Stat_Name = s.Stat_Name /* Check for cumulative */
              JOIN   DBA_Hist_Snapshot ssi ON ssi.DBID = s.DBID AND ssi.Instance_Number = s.Instance_Number AND ssi.Snap_ID = s.Snap_ID
              WHERE   s.Snap_ID >= ss.Min_Snap_ID - 1 /* Including one previous record for LAG */
              AND     s.Snap_ID <= ss.Max_Snap_ID
             )
      WHERE  Snap_ID >= Min_Snap_ID  /* Filter first Snap_ID that is only used for LAG */
      GROUP BY Rounded_Begin_Interval_Time, Stat_Name
      ORDER BY 1, Stat_Name
    ", get_dbid, @time_selection_start, @time_selection_end].concat(@instance ? [@instance] : [])

    osstats_pivot = {}
    stat_names = {}

    # first entry is synthetic
    stat_names['CPU Load'] = { stat_name: 'CPU Load',
                               scale:     2,
                               comments:  "Number of avg. active CPUs in time period.\nDerived from value of BUSY TIME"
    }

    osstats.each do |o|
      # suppress negative values for cumulative statistics at first snapshot after restart
      o.value = 0 if o.cumulative == 'YES' && !o.value.nil? && o.value < 0

      unless osstats_pivot.has_key?(o.rounded_begin_interval_time)
        osstats_pivot[o.rounded_begin_interval_time] = {
            rounded_begin_interval_time:  o.rounded_begin_interval_time,
            min_begin_interval_time:      o.min_begin_interval_time,
            max_end_interval_time:        o.max_end_interval_time,
        }
        osstats_pivot[o.rounded_begin_interval_time].extend(SelectHashHelper)
      end

      osstats_pivot[o.rounded_begin_interval_time][o.stat_name] = o.value
      stat_names[o.stat_name] = { stat_name: o.stat_name, scale: 0} unless stat_names.has_key? o.stat_name           # register stat_name as used
      unless o.value.nil? || o.value.to_i == o.value
        scale_value = o.value - o.value.to_i
        if scale_value != 0 && scale_value.to_s.length > stat_names[o.stat_name][:scale]
          stat_names[o.stat_name][:scale] =  scale_value.to_s.length
        end
      end
    end

    if get_db_version >= '11.2'                                                 # get comments for statistics
      sql_select_all("SELECT REPLACE(Stat_Name, '_', ' ') Stat_Name, Comments, Cumulative FROM v$OSStat").each do |s|
        if stat_names.has_key?(s.stat_name)
          stat_names[s.stat_name][:comments]    = s.comments
          stat_names[s.stat_name][:cumulative]  = s.cumulative
        end
      end
    end

    @osstats    = osstats_pivot.values

    # calculate CPU load
    @osstats.each do |s|
      s['CPU Load'] = s['BUSY TIME']/100/(s[:max_end_interval_time] - s[:min_begin_interval_time]) rescue nil
    end

    @stat_names = stat_names.values

    render_partial
  end

  def show_cpu_count_history_graph
    instance    = prepare_param_instance
    update_area = prepare_param :update_area
    xstart_ms   = prepare_param_int :xstart_ms
    xend_ms     = prepare_param_int :xend_ms

    db_info = sql_select_first_row "SELECT Name, DBID FROM v$Database"

    caption = "DB &#39;#{db_info.name}&#39;: CPU count at the end of AWR snapshots for"
    caption << " instance=#{instance} and"
    where_string = String.new
    where_values = []

    if xstart_ms && xstart_ms                                                   # Second call with range
      start_time = localeDateTime(Time.at(xstart_ms/1000).utc)
      end_time   = localeDateTime(Time.at(xend_ms/1000).utc)
      where_string << " AND ss.End_Interval_Time BETWEEN TO_TIMESTAMP(?, '#{sql_datetime_mask(start_time)}') AND TO_TIMESTAMP(?, '#{sql_datetime_mask(end_time)}') "
      where_values << start_time
      where_values << end_time
      caption << " #{start_time} .. #{end_time}"
    else
      caption << " the whole AWR retention time"
    end
    caption << "<br/>Select a time period in graph for details."

    unique_id           = get_unique_area_id
    next_update_area_id = get_unique_area_id

    data = sql_select_iterator ["\
      SELECT ss.End_Interval_Time, o.Value
      FROM   DBA_Hist_OSStat o
      JOIN   DBA_Hist_Snapshot ss ON ss.DBID = o.DBID AND ss.Instance_Number = o.Instance_Number AND ss.Snap_ID = o.Snap_ID
      WHERE  o.DBID         = ?
      AND    o.Stat_Name = 'NUM_CPUS'
      AND    o.Instance_Number = ?
      #{where_string}
      ORDER BY ss.End_Interval_Time", db_info.dbid, instance].concat(where_values)

    plotselected_handler = "(xstart_ms,xend_ms)=>{
    let json_data            = { instance: #{instance} };
    json_data['xstart_ms']   = xstart_ms;
    json_data['xend_ms']     = xend_ms;
    json_data['update_area'] = '#{next_update_area_id}';

    ajax_html('#{next_update_area_id}', 'dba_history', 'show_cpu_count_history_graph', json_data);
    }"

    output = String.new
    output << "(function(){"
    output << "let data_array = [{ label: 'CPU count', data: ["
    data.each do |d|
      output << "[#{milliSec1970(d.end_interval_time)}, #{d.value}],"
    end
    output << " ] } ];"

    output << "let options = {
plot_diagram: {locale: '#{get_locale}'},
selection: {mode: 'x', color: 'gray', shape: 'bevel', minSize: 4},
plotselected_handler: #{plotselected_handler}
};"
    output << "plot_diagram('#{unique_id}', '#{update_area}', '#{caption}', data_array, options);"
    output << "jQuery('##{update_area}').append('<div id=\"#{next_update_area_id}\"></div>');"
    output << "})();"

    respond_to do |format|
      format.js {render :js => output }
    end

  end

  private
  # Generate <18c-specific part for baseline generation
  # @return [String] SQL script for creating a baseline before Oracle 18c
  def generate_baseline_creation_before_18(sql_id, min_snap_id, max_snap_id, plan_hash_value, force_matching_signature, exact_matching_signature)

    sts_name = 'PANORAMA_STS'

"
-- Caution: DBMS_SQLTUNE requires the Oracle Tuning Pack to be licensed

-- Solution using DBMS_SQLTUNE for Oracle release < 18
DECLARE
  cur           sys_refcursor;
  hit_count     PLS_INTEGER;
/BEGIN
  -- Drop eventually existing SQL Tuning Set (STS)
  BEGIN
    DBMS_SQLTUNE.DROP_SQLSET(sqlset_name => '#{sts_name}');
  EXCEPTION
    WHEN OTHERS THEN
      NULL;
  END;

  -- Create new SQL Tuning Set (STS)
  DBMS_SQLTUNE.CREATE_SQLSET(sqlset_name => '#{sts_name}', description => 'Panorama: SQL Tuning Set for loading plan into SQL Plan Baseline');

  -- Populate STS from AWR, using a time duration when the desired plan was used
  --  Specify the sql_id in the basic_filter (other predicates are available, see documentation)
  OPEN cur FOR
    SELECT VALUE(P)
    FROM TABLE(
       DBMS_SQLTUNE.Select_Workload_Repository(Begin_Snap=>#{min_snap_id}, End_Snap=>#{max_snap_id}, Basic_Filter=>'sql_id = ''#{sql_id}''',attribute_list=>'ALL')
              ) p;
     DBMS_SQLTUNE.LOAD_SQLSET( sqlset_name=> '#{sts_name}', populate_cursor=>cur);
  CLOSE cur;

  -- Load desired plan from STS as SQL Plan Baseline
  -- Filter explicitly for the plan_hash_value here
  hit_count := DBMS_SPM.LOAD_PLANS_FROM_SQLSET(sqlset_name => '#{sts_name}', Basic_Filter=>'plan_hash_value = ''#{plan_hash_value}''');
  IF hit_count = 0 THEN
    RAISE_APPLICATION_ERROR(-20999, 'Error: No plan loaded with DBMS_SPM.LOAD_PLANS_FROM_SQLSET');
  END IF;

  -- Drop SQL Tuning Set (STS) which is not needed no more
  DBMS_SQLTUNE.DROP_SQLSET(sqlset_name => '#{sts_name}');
  -- if you want to check the result of the tuning set then comment out DBMS_SQLTUNE.DROP_SQLSET and execute
  -- SELECT * FROM TABLE(DBMS_SQLTUNE.SELECT_SQLSET(sqlset_name => '#{sts_name}'));
END;
/
"
  end

  # Generate 18c++ specific part for baseline generation
  # @return [String] SQL script for creating a baseline before Oracle 18c
  def generate_baseline_creation_from_18(sql_id, min_snap_id, max_snap_id, plan_hash_value, force_matching_signature, exact_matching_signature)
    "
-- Caution: DBMS_SPM requires the Oracle Diagnostic Pack to be licensed
-- Solution using DBMS_SQLTUNE for Oracle release >= 18
DECLARE
  hit_count     PLS_INTEGER;
BEGIN
  -- Plan direkt aus dem AWR als Baseline laden (begin_snap selbst ist exklusiv)
  hit_count := DBMS_SPM.LOAD_PLANS_FROM_AWR(
                 begin_snap   => #{min_snap_id},
                 end_snap     => #{max_snap_id},
                 basic_filter => q'[sql_id = '#{sql_id}' AND plan_hash_value = #{plan_hash_value}]',
                 fixed        => 'YES',
                 enabled      => 'YES');

  IF hit_count = 0 THEN
    RAISE_APPLICATION_ERROR(-20999, 'Error: No plan loaded with DBMS_SPM.LOAD_PLANS_FROM_AWR');
  END IF;
  DBMS_OUTPUT.PUT_LINE(hit_count || ' plan(s) loaded');
END;
/
"
  end
end #DbaHistoryController

