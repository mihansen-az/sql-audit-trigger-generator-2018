/*
  This dynamically creates an insert, update, and delete trigger based on the database schema.

  For every table in the dbo schema it generates a <TableName>Trigger that writes one row to
  dbo.Audit for each column that changed: table, key value, operation (I/U/D), time, user,
  column name, old value and new value.

  It will skip over any existing table named 'Audit' because this is the table it's expecting
  to write the audit records to.  It also skips over 'ELMAH_Error' since that's used for error
  logging.

  The 'Audit' table can be renamed by changing the OBJECT_ID value below and modifying the
  CREATE TABLE line below that.

  The tables that are skipped are at the bottom of the script.  Make sure not to remove the
  'BASE TABLE' table type because it will then return views which are read-only.

  Requirements for a table to be audited (other tables are skipped and listed at the end):
    - a single-column primary key, stored in Audit.RowId (an INT)
    - a LastUpdatedBy column, which the application sets and which is recorded as PerformedBy

  Re-running the script is safe: it drops and re-creates only the <TableName>Trigger
  triggers it generates, and leaves any other triggers alone.
*/

IF NOT EXISTS (
  SELECT 
    * 
  FROM 
    sysobjects 
  WHERE 
    id = OBJECT_ID(N'[dbo].[Audit]') 
    AND OBJECTPROPERTY(id, N'IsUserTable') = 1
)
  CREATE TABLE dbo.Audit (
    AuditId BIGINT IDENTITY(1,1) NOT NULL,
    TableName VARCHAR(50) NOT NULL,
    RowId INT NOT NULL,
    Operation VARCHAR(10) NOT NULL,
    OccurredAt DATETIME NOT NULL,
    PerformedBy VARCHAR(128) NOT NULL,
    FieldName VARCHAR(50) NOT NULL,
    OldValue VARCHAR(MAX) NOT NULL,
    NewValue VARCHAR(MAX) NOT NULL,

    CONSTRAINT [PK_Audit] PRIMARY KEY CLUSTERED (
      AuditId ASC
    )
  )

GO

DECLARE @TriggerName NVARCHAR(500)
DECLARE @DropTriggerPrefix NVARCHAR(500)
DECLARE @DropTriggerCommand NVARCHAR(500) 

SET 
  @DropTriggerPrefix = 'DROP TRIGGER dbo.'

CREATE TABLE #TriggerName ( 
  NameId INT IDENTITY(1,1), 
  Name NVARCHAR(500) 
) 
INSERT INTO 
  #TriggerName 
SELECT
  tr.name
FROM
  sys.triggers tr
INNER JOIN sys.tables t ON
  t.object_id = tr.parent_id
WHERE
  SCHEMA_NAME(t.schema_id) = 'dbo'
  AND tr.name = t.name + 'Trigger'   -- only the triggers this script generates

DECLARE @NameId INT

WHILE ((SELECT COUNT(*) FROM #TriggerName) > 0) BEGIN 
  SELECT TOP 1
    @NameId = NameId,
    @TriggerName = Name
  FROM
    #TriggerName

  SET @DropTriggerCommand = @DropTriggerPrefix + @TriggerName 
  
  EXECUTE SP_EXECUTESQL @DropTriggerCommand 
  
  DELETE FROM 
    #TriggerName 
  WHERE 
    NameId = @NameId 
END

DROP TABLE #TriggerName

GO

CREATE TABLE #CreateTrigger (
  CreateTriggerId INT IDENTITY(1,1),
  CreateTriggerCommand VARCHAR(MAX)
)
INSERT INTO 
  #CreateTrigger
SELECT 
'
CREATE TRIGGER 
  dbo.' + TABLE_NAME + 'Trigger 
ON 
  dbo.' + TABLE_NAME + ' 
FOR 
  INSERT, 
  UPDATE, 
  DELETE

AS

  DECLARE 
    @bit INT,
    @field INT,
    @maxfield INT,
    @char INT,
    @fieldname VARCHAR(128),
    @tableName VARCHAR(128),
    @PrimaryKeyColumns VARCHAR(MAX),
    @sql VARCHAR(MAX), 
    @UpdateDate VARCHAR(26),
    @Operation CHAR(1),
    @PrimaryKeySelect VARCHAR(MAX)
       
  SET @TableName = ''' + TABLE_NAME + '''
  SET @UpdateDate = CONVERT(VARCHAR(26), GETDATE(), 109)

  SELECT * INTO #Inserted FROM INSERTED
  SELECT * INTO #Deleted FROM DELETED

  IF EXISTS (SELECT * FROM #Inserted)
    IF EXISTS (SELECT * FROM #Deleted)
      SELECT @Operation = ''U''
    ELSE
      SELECT @Operation = ''I''
  ELSE
    SELECT @Operation = ''D''

  SELECT 
    @PrimaryKeySelect = ''CONVERT(VARCHAR(100),'' + ''COALESCE(i.'' + COLUMN_NAME + '', d.'' + COLUMN_NAME + ''))'',
    @PrimaryKeyColumns = COALESCE(@PrimaryKeyColumns + '' AND'', ''ON'') + ''
  i.'' + c.COLUMN_NAME + '' = d.'' + c.COLUMN_NAME
  FROM
    INFORMATION_SCHEMA.TABLE_CONSTRAINTS pk
  INNER JOIN INFORMATION_SCHEMA.KEY_COLUMN_USAGE c ON
    c.TABLE_NAME = pk.TABLE_NAME
    AND c.CONSTRAINT_NAME = pk.CONSTRAINT_NAME
  WHERE   
    pk.TABLE_NAME = @TableName
    AND CONSTRAINT_TYPE = ''PRIMARY KEY''

  DECLARE @UserName VARCHAR(128)

  SELECT 
    @UserName = i.LastUpdatedBy
  FROM
    #Inserted i

  SELECT
    @UserName = ISNULL(@UserName, d.LastUpdatedBy)
  FROM
    #Deleted d

  SELECT
    @field = 0, 
    @maxfield = MAX(COLUMNPROPERTY(OBJECT_ID(TABLE_SCHEMA + ''.'' + TABLE_NAME), COLUMN_NAME, ''ColumnID'')) 
  FROM 
    INFORMATION_SCHEMA.COLUMNS 
  WHERE 
    TABLE_NAME = @TableName
    AND TABLE_SCHEMA = ''dbo''

  WHILE @field < @maxfield BEGIN
    SELECT 
      @field = MIN(COLUMNPROPERTY(OBJECT_ID(TABLE_SCHEMA + ''.'' + TABLE_NAME), COLUMN_NAME, ''ColumnID'')) 
    FROM 
      INFORMATION_SCHEMA.COLUMNS 
    WHERE 
      TABLE_NAME = @TableName 
      AND TABLE_SCHEMA = ''dbo''
      AND COLUMNPROPERTY(OBJECT_ID(TABLE_SCHEMA + ''.'' + TABLE_NAME), COLUMN_NAME, ''ColumnID'') > @field

    SELECT @bit = (@field - 1) % 8 + 1
    SELECT @bit = POWER(2, @bit - 1)
    SELECT @char = ((@field - 1) / 8) + 1

    IF SUBSTRING(COLUMNS_UPDATED(), @char, 1) & @bit > 0 OR @Operation IN (''I'',''D'') BEGIN
      SELECT 
        @fieldname = COLUMN_NAME 
      FROM 
        INFORMATION_SCHEMA.COLUMNS 
      WHERE 
        TABLE_NAME = @TableName 
        AND TABLE_SCHEMA = ''dbo''
        AND COLUMNPROPERTY(OBJECT_ID(TABLE_SCHEMA + ''.'' + TABLE_NAME), COLUMN_NAME, ''ColumnID'') = @field
        
      SELECT @sql = ''
INSERT Audit (    
  TableName, 
  RowId,
  Operation,
  OccurredAt,
  PerformedBy,
  FieldName,
  OldValue,
  NewValue
)
SELECT 
  '''''' + @TableName + '''''',
  '' + @PrimaryKeySelect + '',
  '''''' + @Operation + '''''',
  '''''' + @UpdateDate + '''''',
  '''''' + @UserName + '''''',
  '''''' + @fieldname + '''''',
  '' + ''ISNULL(CONVERT(VARCHAR(MAX), d.'' + @fieldname + ''), ''''''''),
  '' + ''ISNULL(CONVERT(VARCHAR(MAX), i.'' + @fieldname + ''), '''''''')
FROM 
  #Inserted i 
FULL OUTER JOIN #Deleted d '' + @PrimaryKeyColumns + ''
WHERE 
  i.'' + @fieldname + '' <> d.'' + @fieldname + '' 
  OR (i.'' + @fieldname + '' IS NULL AND d.'' + @fieldname + '' IS NOT NULL)'' + '' 
  OR (i.'' + @fieldname + '' IS NOT NULL AND d.'' + @fieldname + '' IS NULL)'' 
  
      EXEC(@sql)
    END
  END
'
FROM
  information_schema.tables tbl
WHERE
  TABLE_SCHEMA = 'dbo'
  AND TABLE_NAME <> 'Audit'
  AND TABLE_NAME <> 'ELMAH_Error'
  AND TABLE_NAME <> 'ListItem'
  AND TABLE_NAME <> 'ListItemType'
  AND TABLE_NAME <> 'sysdiagrams'
  AND TABLE_TYPE = 'BASE TABLE'
  -- exactly one primary key column (it is stored in Audit.RowId)
  AND (
    SELECT COUNT(*)
    FROM INFORMATION_SCHEMA.TABLE_CONSTRAINTS pk
    INNER JOIN INFORMATION_SCHEMA.KEY_COLUMN_USAGE c ON
      c.TABLE_SCHEMA = pk.TABLE_SCHEMA
      AND c.TABLE_NAME = pk.TABLE_NAME
      AND c.CONSTRAINT_NAME = pk.CONSTRAINT_NAME
    WHERE
      pk.TABLE_SCHEMA = tbl.TABLE_SCHEMA
      AND pk.TABLE_NAME = tbl.TABLE_NAME
      AND pk.CONSTRAINT_TYPE = 'PRIMARY KEY'
  ) = 1
  -- a LastUpdatedBy column to record who made the change
  AND EXISTS (
    SELECT *
    FROM INFORMATION_SCHEMA.COLUMNS col
    WHERE
      col.TABLE_SCHEMA = tbl.TABLE_SCHEMA
      AND col.TABLE_NAME = tbl.TABLE_NAME
      AND col.COLUMN_NAME = 'LastUpdatedBy'
  )
ORDER BY
  TABLE_NAME

DECLARE @CreateTriggerId INT
DECLARE @TriggerCommand NVARCHAR(MAX)

WHILE ((SELECT COUNT(*) FROM #CreateTrigger) > 0) BEGIN 
  SELECT TOP 1
    @CreateTriggerId = CreateTriggerId,
    @TriggerCommand = CreateTriggerCommand
  FROM
    #CreateTrigger

  EXECUTE SP_EXECUTESQL @TriggerCommand 
  
  DELETE FROM 
    #CreateTrigger 
  WHERE 
    CreateTriggerId = @CreateTriggerId 
END

DROP TABLE #CreateTrigger

-- Report which tables are audited, and why any others were skipped
SELECT
  t.name AS TableName,
  CASE
    WHEN tr.name IS NOT NULL THEN 'Audited'
    WHEN t.name IN ('Audit', 'ELMAH_Error', 'ListItem', 'ListItemType', 'sysdiagrams') THEN 'Skipped: excluded by name'
    WHEN COL_LENGTH('dbo.' + QUOTENAME(t.name), 'LastUpdatedBy') IS NULL THEN 'Skipped: no LastUpdatedBy column'
    ELSE 'Skipped: needs a single-column primary key'
  END AS Status
FROM
  sys.tables t
LEFT JOIN sys.triggers tr ON
  tr.parent_id = t.object_id
  AND tr.name = t.name + 'Trigger'
WHERE
  SCHEMA_NAME(t.schema_id) = 'dbo'
ORDER BY
  t.name
