require 'test_helper'
require 'minitest/mock'

class SqlTextExpanderTest < ActiveSupport::TestCase

  setup do
    set_session_test_db_context
  end

  def drop_object_if_exists(object_type, name)
    if PanoramaConnection.sql_select_one(["SELECT COUNT(*) FROM User_Objects WHERE Object_Type = ? AND Object_Name = ?", object_type, name]) > 0
      PanoramaConnection.sql_execute("DROP #{object_type} #{name}")
    end
  end

  def expander_test_objects
    [['VIEW', 'V_EXP2'], ['VIEW', 'V_EXP1'], ['VIEW', 'V_CYC1'], ['VIEW', 'V_CYC2'], ['TABLE', 'T_EXP']]
  end

  test "expand" do
    assert_nil SqlTextExpander.expand(nil)
    return if get_db_version < '12.1'                                           # WITH FUNCTION requires 12.1
    expander_test_objects.each { |type, name| drop_object_if_exists(type, name) }
    begin
      PanoramaConnection.sql_execute "CREATE TABLE T_EXP (ID NUMBER, Name VARCHAR2(20))"
      PanoramaConnection.sql_execute "CREATE VIEW V_EXP1 AS SELECT ID, Name FROM T_EXP WHERE ID > 0"
      expanded_sql = SqlTextExpander.expand("SELECT * FROM V_EXP1")
      assert_match(/T_EXP/i, expanded_sql, "View V_EXP1 should be replaced by its SQL text")

      # Structure of the statement is kept by own implementation
      expanded_sql = SqlTextExpander.expand("SELECT a.ID FROM V_EXP1 a JOIN T_EXP b ON b.ID = a.ID ORDER BY a.ID FETCH FIRST 5 ROWS ONLY")
      assert_match(/JOIN T_EXP b ON b.ID = a.ID ORDER BY a.ID FETCH FIRST 5 ROWS ONLY\z/i, expanded_sql, 'ANSI join and FETCH kept')

      # DBMS_UTILITY.expand_sql_text is used if own implementation fails
      SqlTextExpander.stub(:new, -> { raise 'Simulated error' }) do
        expanded_sql = SqlTextExpander.expand("SELECT * FROM V_EXP1")
        assert_match(/"T_EXP"/i, expanded_sql, "Fallback to DBMS_UTILITY.expand_sql_text")
      end
    ensure
      expander_test_objects.each { |type, name| drop_object_if_exists(type, name) }
    end

    # SYS.USER$ is protected on autonomous DB, so views based on it cannot be expanded there
    unless PanoramaConnection.autonomous_database?
      expanded_sql = SqlTextExpander.expand("SELECT * FROM SYS.DBA_Users")
      assert_match(/USER\$/i, expanded_sql, "View DBA_Users should be replaced by its SQL text")
    end
  end

  test "expand by parser" do
    assert_nothing_raised do
      return if get_db_version < '12.1'                                           # WITH FUNCTION requires 12.1
      expander_test_objects.each { |type, name| drop_object_if_exists(type, name) }
      begin
        PanoramaConnection.sql_execute "CREATE TABLE T_EXP (ID NUMBER, Name VARCHAR2(20))"
        PanoramaConnection.sql_execute "CREATE VIEW V_EXP1 AS SELECT ID, Name FROM T_EXP WHERE ID > 0"
        PanoramaConnection.sql_execute "CREATE VIEW V_EXP2 AS SELECT v.ID FROM V_EXP1 v"

        # Not existing table is kept, DBMS_UTILITY.expand_sql_text would fail here
        expanded_sql = SqlTextExpander.expand("SELECT x.ID FROM V_EXP2 x JOIN Not_Existing_XY n ON n.ID = x.ID")
        assert_match(/FROM \(\/\* View \w+\.V_EXP2 \*\/ SELECT v.ID FROM \(\/\* View \w+\.V_EXP1 \*\/ SELECT ID, Name FROM T_EXP WHERE ID > 0\) v\) x JOIN Not_Existing_XY n/i, expanded_sql)

        # Public synonym V$SESSION is replaced by the text of view SYS.V_$SESSION, which accesses the fixed view V$SESSION that is not expanded further
        expanded_sql = SqlTextExpander.expand("SELECT s.SID FROM v$session s JOIN Not_Existing_XY n ON n.ID = s.SID")
        assert_match(/\ASELECT s.SID FROM \(\/\* View SYS\.V_\$SESSION \*\/ select .*SID.* from v\$session\s*\) s JOIN Not_Existing_XY n/im, expanded_sql)

        expander = SqlTextExpander.new
        username = PanoramaConnection.username.upcase

        # Original name is kept as alias, CTE names are not resolved
        expanded_sql = expander.expand_by_parser("WITH V_EXP2 AS (SELECT 1 ID FROM DUAL) SELECT V_EXP1.ID FROM #{username}.V_EXP1, V_EXP2", username)
        assert_match(/FROM \(\/\* View #{username}\.V_EXP1 \*\/ SELECT ID, Name FROM T_EXP WHERE ID > 0\) V_EXP1, V_EXP2\z/i, expanded_sql)

        # Circular references must not lead to infinite loops
        PanoramaConnection.sql_execute "CREATE FORCE VIEW V_CYC1 AS SELECT * FROM V_CYC2"
        PanoramaConnection.sql_execute "CREATE OR REPLACE FORCE VIEW V_CYC2 AS SELECT * FROM V_CYC1"
        expanded_sql = expander.expand_by_parser("SELECT * FROM V_CYC1", username)
        assert_match(/V_CYC1/i, expanded_sql)
      ensure
        expander_test_objects.each { |type, name| drop_object_if_exists(type, name) }
      end
    end
  end
end
