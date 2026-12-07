# encoding: utf-8
module DbaSchemaHelper

  def explain_calc_free_space_by_avg_row_len
    "

Theoretical net size of uncompressed object without free space calculated by Avg_Row_Len*Num_Rows considering also block header, PCT_FREE, INI_TRANS.

May be inaccurate due to old or partial analyze with estimated average row length or object compression or function expressions in index.
For exact values click for calculation with DBMS_SPACE.SPACE_USAGE."
  end


  def calc_free_space_mb_by_avg_row_len(avg_row_len, num_rows, pct_free, ini_trans, blocksize, size_mb, segment_type, segment_blocks, unique:)
    if segment_type['TABLE']
      calc_free_space_mb_table(avg_row_len, num_rows, pct_free, ini_trans, blocksize, size_mb)
    else
      if segment_type['INDEX']
        calc_free_space_mb_index(avg_row_len, num_rows, pct_free, ini_trans, blocksize, segment_blocks, unique: unique)
      else
        nil
      end
    end
  end

  def calc_free_space_pct_by_avg_row_len(avg_row_len, num_rows, pct_free, ini_trans, blocksize, size_mb, segment_type, segment_blocks, unique:)
    if segment_type['TABLE']
      free_mb = calc_free_space_mb_table(avg_row_len, num_rows, pct_free, ini_trans, blocksize, size_mb)
    else
      if segment_type['INDEX']
        free_mb = calc_free_space_mb_index(avg_row_len, num_rows, pct_free, ini_trans, blocksize, segment_blocks, unique: unique)
      else
        free_mb = nil
      end
    end
    free_mb * 100.0 / size_mb rescue nil
  end

  def calc_compression_ratio(avg_row_len, num_rows, pct_free, ini_trans, blocksize, size_mb, segment_type, segment_blocks, unique:)
    if segment_type['TABLE']
      calc_needed_space_mb_table(avg_row_len, num_rows, pct_free, ini_trans, blocksize) / size_mb
    else
      if segment_type['INDEX']
        (size_mb - calc_free_space_mb_index(avg_row_len, num_rows, pct_free, ini_trans, blocksize, segment_blocks, unique: unique)) / size_mb
      end
    end
  rescue Exception
      nil
  end

  def calc_mbytes_uncompressed(avg_row_len, num_rows, pct_free, ini_trans, blocksize, size_mb, segment_type, segment_blocks, unique:)
    if segment_type['TABLE']
      calc_needed_space_mb_table(avg_row_len, num_rows, pct_free, ini_trans, blocksize)
    else
      if segment_type['INDEX']
        size_mb - calc_free_space_mb_index(avg_row_len, num_rows, pct_free, ini_trans, blocksize, segment_blocks, unique: unique)
      end
    end
  rescue
    nil
  end

  def block_header_size(ini_trans)
    if !defined?(@block_header_size_without_ini_trans)
      @block_header_size_without_ini_trans =                                    # Ensure calling expensive calculation only once per request
        PanoramaConnection.block_common_header_size       +
        PanoramaConnection.unsigned_byte_4_size           +
        PanoramaConnection.transaction_fixed_header_size  +
        PanoramaConnection.data_header_size
    end

    if !defined?(@transaction_variable_header_size)                             # Ensure calling expensive calculation only once per request
      @transaction_variable_header_size = PanoramaConnection.transaction_variable_header_size
    end

    @block_header_size_without_ini_trans + @transaction_variable_header_size * (ini_trans - 1)
  end

  def table_directory_entry_size
    @table_directory_entry_size = PanoramaConnection.table_directory_entry_size if !defined?(@table_directory_entry_size) # Ensure calling expensive calculation only once per request
    @table_directory_entry_size
  end

  def rowid_size
    @rowid_size = PanoramaConnection.rowid_size if !defined?(@rowid_size)       # Ensure calling expensive calculation only once per request
    @rowid_size
  end

  # Theoretical net size of uncompressed object without free space
  # @param [Integer] avg_row_len The avaerage row length optionally corrected by the length of metadata only columns https://jonathanlewis.wordpress.com/2025/09/29/rowlen-surprise/
  def calc_needed_space_mb_table(avg_row_len, num_rows, pct_free, ini_trans, blocksize)
    data_size_per_block_without_row_dir =  ((blocksize - block_header_size(ini_trans)) * (1 - pct_free/100.0) - table_directory_entry_size).to_i

    rows_per_block = (data_size_per_block_without_row_dir / (avg_row_len + 5)).to_i             # Avg_Row_Len + 2 bytes row directory + 3 bytes row header. Assuming the last partial row does not fit into the block

    needed_blocks     = (num_rows / rows_per_block).to_i + 1

    (needed_blocks * blocksize).to_f / (1024 * 1024)
  rescue
    nil
  end


  # @param [Integer] avg_row_len The avaerage row length optionally corrected by the length of metadata only columns https://jonathanlewis.wordpress.com/2025/09/29/rowlen-surprise/
  def calc_free_space_mb_table(avg_row_len, num_rows, pct_free, ini_trans, blocksize, size_mb)
    size_mb - calc_needed_space_mb_table(avg_row_len, num_rows, pct_free, ini_trans, blocksize)
  rescue
    nil
  end

  # @param [Integer] avg_row_len The avaerage row length optionally corrected by the length of metadata only columns https://jonathanlewis.wordpress.com/2025/09/29/rowlen-surprise/
  def calc_free_space_pct_table(avg_row_len, num_rows, pct_free, ini_trans, blocksize, size_mb)
    calc_free_space_mb_table(avg_row_len, num_rows, pct_free, ini_trans, blocksize, size_mb) * 100.0 / size_mb rescue nil
  end

  def calc_free_space_mb_index(
      avg_row_len,                                                              # Sum ov Avg_Col_Len of all index columns
      num_rows,                                                                 # Num_Rows of index
      pct_free,
      init_trans,
      block_size,
      segment_blocks,
      unique:
  )

    # available data size within one DB block in bytes, considering block header, PCT_FREE, INI_TRANS and table directory entry size
    data_size = ((block_size - block_header_size(init_trans)) * (1 - pct_free/100.0) - table_directory_entry_size).to_i

    # Size of one row in leaf block in bytes
    # The length byte per column is 3 bytes if the value is larger than 250 bytes, otherwise 1 byte. in DBA_Tab_Columns.Avg_Col_Len the length byte is already included
    # (avg_row_len > 250 ? 3 : 1) +     # Length byte per column (3 bytes if value > 250 bytes, otherwise 1 byte)
    entry_size = avg_row_len +
                 2 +                               # Flag-Byte and Lock-Byte
                 6+(unique ? 0 : 1 )               # ROWID with length byte (stored as additional column for Non-Unique)

    entries_per_leaf_block = (data_size / entry_size).to_i                      # The number of entries that fit into one leaf block
    leaf_blocks = (num_rows / entries_per_leaf_block).to_i                      # The number of leaf blocks needed to store all entries in the index
    branch_blocks = (leaf_blocks / 300).to_i                                    # 300 = average fan-out of branch blocks by leaf blocks
    calc_index_blocks = leaf_blocks + branch_blocks                             # Calculated number of blocks needed to store the index (leaf + branch blocks)
    result = (segment_blocks - calc_index_blocks) * block_size.to_f / (1024 * 1024)
    result
  rescue
    nil
  end

  def calc_free_space_pct_index(avg_row_len, num_rows, pct_free, ini_trans, blocksize, size_mb, segment_blocks, unique:)
    calc_free_space_mb_index(avg_row_len, num_rows, pct_free, ini_trans, blocksize, segment_blocks, unique: unique) * 100.0 / size_mb rescue nil
  end

  # Decide which view name to use for unified audit trail depending on the database version and mode (CDB or non-CDB).
  # @return [String] The view name for unified audit trail to use
  def unified_audit_trail_view_name
    if get_db_version >= '18' && PanoramaConnection.is_cdb? && PanoramaConnection.con_id == 1
      'CDB_Unified_Audit_Trail'
    else
      'Unified_Audit_Trail'
    end
  end
end