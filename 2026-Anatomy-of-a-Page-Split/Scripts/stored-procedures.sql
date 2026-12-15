USE [Experiment];
GO

create or alter proc [dbo].[p_IndexPhysicalStatsReport] @TableName sysname as
	select index_id
		, index_type_desc
		, index_level as [Level]
		, round(avg_page_space_used_in_percent, 1) as PCTFull -- Fullness
		, page_count as Pages
		, record_count as TotalRows
		, round(record_count * 1e0 / nullif(page_count, 0), 3) as SlotsTakenPerPage
		, floor(record_count * 100e0 / nullif(page_count, 0) / avg_page_space_used_in_percent) as TotalSlotsPerPage
	from sys.dm_db_index_physical_stats(db_id(), OBJECT_ID(@TableName), null, null, 'DETAILED')
	order by index_id, [Level] desc;
go

create or alter proc [dbo].[p_PageAllocationsReport] @TableName sysname as
	select index_id
		, allocated_page_page_id as page_id
		, page_type_desc
		, page_level
		, previous_page_page_id
		, next_page_page_id
	from sys.dm_db_database_page_allocations(db_id(), OBJECT_ID(@TableName), null, null, 'DETAILED') 
	where is_allocated = 1
		and is_iam_page = 0;
go

create or ALTER PROC [dbo].[p_TransactionLogReport] 
	@TableName sysname,
	@IndexID int = NULL
AS
	-- Use sys.fn_dblog to get what's in the transaction log for this table.
	-- @IndexID - 1 means the clustered index alone. NULL means all indexes.

	-- #IntLookup is for finding int values in the contents.
	-- It's tricky converting an integer to a little-endian hex value.
	-- Reverse converts hex to string. So convert it back.
	select [value] as IntValue
		, '%' + convert(varchar, cast(reverse(cast([value] as binary)) as binary(4)), 2) + '%' as Matching
		, '%' + convert(varchar, cast(reverse(cast([value] as binary)) as binary(4)), 2) + '0%' as Mismatch
	into #IntLookup
	from GENERATE_SERIES(0, 1000);

	-- #PageLookup is mainly for finding page IDs in the contents.
	SELECT index_id 
		, allocation_unit_id AS AllocationUnitID
		, REPLACE(page_type_desc, '_PAGE', '') AS PageType
		, allocated_page_page_id AS PageID
		, '0001:' + CONVERT(CHAR(8), CAST(allocated_page_page_id AS binary(4)), 2) AS LogPageID
		, '%' + CONVERT(CHAR(8), CAST(REVERSE(CAST(allocated_page_page_id AS binary(4))) AS binary(4)), 2) + '%' AS Matching
	INTO #PageLookup
	FROM sys.dm_db_database_page_allocations(DB_ID(), OBJECT_ID(@TableName), NULL, 1, 'DETAILED')
	WHERE is_allocated = 1
		AND is_iam_page = 0;

	-- The RemotePageID value is determined by converting page IDs to hex 
	-- and then searching for that hex in the contents.
	with dblog as (
		SELECT l.[CURRENT LSN] as CurrentLSN
			, p.index_id
			, p.PageID
			, p.PageType
			, l.Context
			, l.Operation
			, l.[Slot ID] as SlotID
			, CONVERT(CHAR(100), l.[RowLog Contents 0], 2) as Contents
		FROM sys.fn_dblog(NULL, NULL) l
		JOIN #PageLookup p ON l.[Page ID] = p.LogPageID
		WHERE l.Context NOT IN ('LCX_IAM', 'LCX_PFS', 'LCX_GAM', 'LCX_NULL')
			AND l.Operation NOT IN ('LOP_INSYSXACT')
			and p.index_id = ISNULL(@IndexID, index_id)
	)
	select index_id
			, PageID
			, PageType
			, Context
			, Operation
			, SlotID
			, (select top 1 i.IntValue from #IntLookup i where l.Contents LIKE i.Matching and l.Contents not LIKE i.Mismatch) as ColumnValue
			, (SELECT p.PageID FROM #PageLookup p WHERE l.Contents LIKE p.Matching) AS RemotePageID
			, CONVERT(CHAR(50), Contents, 2) as RawContents
	from dblog l
	ORDER BY CurrentLSN;
go

CREATE OR ALTER PROC [dbo].[p_DecodePages]
	@TableName sysname,
	@IndexID int = NULL,
	@Printout tinyint = 3,
	@IsLeafLevelOnly bit = 1
as
	/*
		Collect the results of DBCC PAGE of every page in the table.

			@IndexID - 1 means the clustered index alone. NULL means all indexes.

			@Printout - 4th parameter of DBCC PAGE.
				0 - Headers only.
				1 - Plus hex dumps and slot array.
				2 - Headers and hex dumps.
				3 - Plus interpretations.

			@IsLeafLevelOnly - Zero means include index pages. That's root and intermediate levels.

		REQUIREMENT: 
		Requires the calling proc to create a temp table as in this example.
		This is to avoid the "INSERT EXEC statement cannot be nested" error.

		EXAMPLE:
			CREATE TABLE #DecodePagesResults (
				PageID INT NOT NULL
				, ParentObject sysname NOT NULL
				, [Object] sysname NOT NULL
				, Field sysname NOT NULL
				, [VALUE] sysname NOT NULL
			);

			exec [dbo].[p_DecodeAllTablePages] '[dbo].[FatCluster]', 1, 3, 1;
	*/

	if @Printout = 3 and @IsLeafLevelOnly = 0 throw 50000, '@Printout = 3 is incompatible with @IsLeafLevelOnly = 0.', 1;

	if OBJECT_ID('tempdb.dbo.#DecodePagesResults') is null throw 5000, 'The required #DecodePagesResults temp table does not exists.', 1;

	declare @TableID int = OBJECT_ID(@TableName, 'U'); -- U means user defined table.

	if @TableID is null throw 50000, 'User defined table not found.', 1;

	-- DBCC PAGE output for a single page.
	CREATE TABLE #PageResults (
		ParentObject sysname NOT NULL -- Holds slot and offset.
		, [Object] sysname NOT NULL -- Holds the slot when the field is Record Type.
		, Field sysname NOT NULL -- Column name
		, [VALUE] sysname NOT NULL -- Either "PRIMARY_RECORD" or the clustered index column value.
	);

	-- Enumerate the data pages.
	SELECT IDENTITY(INT) AS EnumeratedID, *
	INTO #EnumeratedPages
	FROM sys.dm_db_database_page_allocations(DB_ID(), @TableID, NULL, 1, 'DETAILED')
	WHERE is_allocated = 1
		AND is_iam_page = 0
		and index_id = ISNULL(@IndexID, index_id)
		and (
			page_type_desc = 'DATA_PAGE' -- Exclude index pages like root and intermediate levels.
			or @IsLeafLevelOnly = 0
		);

	DECLARE @ThisEnumeratedID INT = SCOPE_IDENTITY(); -- Start WITH the MAX EnumeratedID.
	DECLARE @Instruction nvarchar(MAX);
	DECLARE @PageID INT;

	-- This flag changes the results of DBCC into query results.
	DBCC TRACEON(3604);

	WHILE @ThisEnumeratedID > 0 BEGIN;
		-- Get the matching PageID.
		SELECT @PageID = allocated_page_page_id FROM #EnumeratedPages WHERE EnumeratedID = @ThisEnumeratedID;

		-- Build the instruction.
		SET @Instruction = CONCAT('DBCC PAGE(''', DB_NAME(), ''', 1, ', @PageID, ', ', @Printout, ') WITH TABLERESULTS;');

		print @Instruction;

		-- Execute the instruction and dump the results into a temp table.
		INSERT #PageResults EXEC (@Instruction);

		-- Transfer the results into the larger collection.
		INSERT #DecodePagesResults (PageID, ParentObject, [Object], Field, [VALUE])
		SELECT @PageID, ParentObject, [Object], Field, [VALUE] 
		FROM #PageResults;

		TRUNCATE TABLE #PageResults;

		SET @ThisEnumeratedID -= 1;
	END;
go

create or alter proc [dbo].[p_SlotArrayReport] 
	@TableName sysname,
	@IndexID int = NULL
as
	-- Returns the slot array for all the pages of a table.
	-- The slot array columns are Slot and HexOffset.

	-- Temp table required by p_DecodePages.
	CREATE TABLE #DecodePagesResults (
		PageID INT NOT NULL
		, ParentObject sysname NOT NULL
		, [Object] sysname NOT NULL
		, Field sysname NOT NULL
		, [VALUE] sysname NOT NULL
	);

	exec [dbo].[p_DecodePages] 
		@TableName = @TableName, 
		@IndexID = @IndexID, 
		@Printout = 1, 
		@IsLeafLevelOnly = 0;

	select r.PageID
		, MAX(IIF(s.ordinal = 1, s.[value], null)) as Slot
		, MAX(IIF(s.ordinal = 4, s.[value], null)) as Offset
	from #DecodePagesResults r
	cross apply string_split(r.[VALUE], ' ', 1) s
	where r.ParentObject = 'DATA:'
		and r.[Object] = 'OFFSET TABLE:'
		and r.[VALUE] <> 'Row - Offset'
	group by r.PageID, r.[VALUE]
	order by r.PageID, Slot;
go

CREATE OR ALTER PROC [dbo].[p_TableStorageData]
	@TableName sysname,
	@IndexID int = NULL
AS
	/*
		@IndexID - 1 means the clustered index alone. NULL means all indexes.

		REQUIREMENT: 
		Requires the calling proc to create a temp table as in this example.
		This is to avoid the "INSERT EXEC statement cannot be nested" error.

		EXAMPLE:
			CREATE TABLE #TableStorageDataResults (
				ColumnValue int NOT NULL
				, PageID INT NOT NULL
				, Slot int NOT NULL
				, Offset int NOT NULL
				, [Length] int NOT NULL
			);

			exec [dbo].[p_TableStorageData] '[dbo].[FatCluster]', 1;
	*/

	-- Temp table required by p_DecodePages.
	CREATE TABLE #DecodePagesResults (
		PageID INT NOT NULL
		, ParentObject sysname NOT NULL
		, [Object] sysname NOT NULL
		, Field sysname NOT NULL
		, [VALUE] sysname NOT NULL
	);

	exec [dbo].[p_DecodePages] 
		@TableName = @TableName, 
		@IndexID = @IndexID, 
		@Printout = 3, 
		@IsLeafLevelOnly = 1;

	-- @ClusteredIndexColumnName is used to find the rows with the clustered index column value.
	-- If it's a compound index, let's just hope the first column is useful.
	DECLARE @ClusteredIndexColumnName sysname = (
		SELECT top 1 COL_NAME(object_id, column_id)
		FROM sys.index_columns
		WHERE object_id = OBJECT_ID(@TableName)
			AND index_id = 1 -- 1 means clustered index.
		order by column_id
	);

	-- For excluding deleted rows. those are the ones with GHOST_DATA_RECORD.
	SELECT e.PageID, s.[value] AS Slot
	INTO #PrimaryRecords
	FROM #DecodePagesResults e
	CROSS apply string_split(e.[Object], ' ', 1) s
	WHERE e.Field = 'Record Type'
		AND e.[VALUE] = 'PRIMARY_RECORD'
		AND s.ordinal = 2; -- The second word is the slot.

	WITH SlotArray AS (
			-- Get the column value and the slot array.
			-- Splitting up ParentObject gives us the slot and offest.
			SELECT e.PageID
				, CAST(e.[VALUE] AS INT) AS ColumnValue
				, CAST(MAX(IIF(s.ordinal = 2, s.[value], NULL)) AS INT) AS Slot
				, MAX(IIF(s.ordinal = 4, s.[value], NULL)) AS Offset
				, CAST(MAX(IIF(s.ordinal = 6, s.[value], NULL)) AS INT) AS [Length]
			FROM #DecodePagesResults e
			CROSS apply string_split(e.ParentObject, ' ', 1) s
			WHERE e.Field = @ClusteredIndexColumnName
			GROUP BY e.PageID, e.[VALUE]
		)
	insert #TableStorageDataResults (ColumnValue, PageID, Slot, Offset, [Length])
	SELECT sa.ColumnValue
		, sa.PageID
		, sa.Slot
		, CAST(CONVERT(varbinary, STUFF(sa.Offset, 3, 0, REPLICATE('0', LEN(sa.Offset) % 2)), 1) AS INT) AS Offset
		, sa.[Length]
	FROM SlotArray sa
	-- JOIN IN PrimaryRecord so that GHOST_DATA_RECORDs get excluded.
	JOIN #PrimaryRecords pr ON sa.PageID = pr.PageID AND sa.Slot = pr.Slot
go

CREATE OR ALTER PROC [dbo].[p_TableStorageReport] 
	@TableName sysname,
	@IndexID int = NULL
AS
	CREATE TABLE #TableStorageDataResults (
		ColumnValue int NOT NULL
		, PageID INT NOT NULL
		, Slot int NOT NULL
		, Offset int NOT NULL
		, [Length] int NOT NULL
	);

	exec [dbo].[p_TableStorageData] @TableName, 1;

	declare @Length int = (select AVG([Length]) from #TableStorageDataResults);

	select ColumnValue
		, PageID
		, Slot
		, ROUND((Offset - 96e0) / @Length, 0) AS PhysicalSlot
	from #TableStorageDataResults 
	order by ColumnValue;
go


