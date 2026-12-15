use [Experiment];
go

create or alter proc #p_DBLog @TableName sysname as
	declare @AllocationUnitID bigint = (
		select distinct allocation_unit_id
		from sys.dm_db_database_page_allocations(db_id(), OBJECT_ID(@TableName), null, null, 'DETAILED') 
	);

	select Operation
		, Context
		, cast(convert(binary(4), substring([Page ID], 6), 2) as int) as PageID
		, [Slot ID]
		, convert(char(25), [RowLog Contents 0], 2) as DataHex
	from sys.fn_dblog(null, null) 
	where AllocUnitId = @AllocationUnitID
		and Context not in ('LCX_IAM', 'LCX_PFS', 'LCX_GAM') -- Internal allocation mappings
		and Operation not in ('LOP_INSYSXACT') -- For system level transactions
	order by [Current LSN];
go

-- ============================================================================

drop table if exists [dbo].[FatCluster];
go

create table [dbo].[FatCluster] (
	FatClusterID int not null identity
	, ClusterFiller char(796) not null default '-'
	, RowFiller char(810) not null default '-'

	, constraint PK_FatCluster primary key clustered (FatClusterID, ClusterFiller)
);
go

insert [dbo].[FatCluster] select '-', '-' from GENERATE_SERIES(1, 5);

--exec [dbo].[p_IndexPhysicalStatsReport] '[dbo].[FatCluster]';

insert [dbo].[FatCluster] select '-', '-';

exec [dbo].[p_IndexPhysicalStatsReport] '[dbo].[FatCluster]';

/*
	insert [dbo].[FatCluster] select '-', '-' from GENERATE_SERIES(1, 44);

	exec [dbo].[p_IndexPhysicalStatsReport] '[dbo].[FatCluster]';

	insert [dbo].[FatCluster] select '-', '-';

	exec [dbo].[p_IndexPhysicalStatsReport] '[dbo].[FatCluster]';
--*/

/*
	exec [dbo].[p_PageAllocationsReport] '[dbo].[FatCluster]';

	-- ========================================================================

	select *--, %%physloc%%
	from [dbo].[FatCluster]
	cross apply sys.fn_PhysLocCracker(%%physloc%%);

	select page_id, count(*) as slots
	from [dbo].[FatCluster]
	cross apply sys.fn_PhysLocCracker(%%physloc%%)
	group by page_id
	order by page_id;

	-- ========================================================================

	DBCC TRACEON(3604);

	declare @PageID int = (
		select top 1 allocated_page_page_id as page_id
		from sys.dm_db_database_page_allocations(db_id(), OBJECT_ID('[dbo].[FatCluster]'), null, null, 'DETAILED') 
		where is_iam_page = 0
			--and page_type_desc = 'INDEX_PAGE'
	);

	declare @Instruction nvarchar(max) = concat('DBCC PAGE(''', db_name(), ''', 1, ', @PageID, ', 3) WITH TABLERESULTS;');

	exec (@Instruction);

	-- ========================================================================

	exec [dbo].[p_SlotArrayReport] '[dbo].[FatCluster]';

	exec [dbo].[p_TableStorageReport] '[dbo].[FatCluster]';

	-- ========================================================================

	exec #p_DBLog '[dbo].[FatCluster]';

	exec [dbo].[p_TransactionLogReport] '[dbo].[FatCluster]';
--*/


