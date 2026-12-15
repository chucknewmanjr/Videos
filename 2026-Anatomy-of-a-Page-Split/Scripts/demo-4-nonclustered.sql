use [Experiment];
go

drop table if exists [dbo].[Combo];
go

create table [dbo].[Combo] (
	ComboID int not null identity constraint PK_Combo primary key clustered
	, ForeignKeyID int not null
	, ForeignKeyFiller char(794) not null
	, RowFiller char(807) NOT NULL
	-- ===== NONCLUSTERED INDEX =====
	, index IX_ForeignKey (ForeignKeyID, ForeignKeyFiller)
	--, index IX_ForeignKey (ForeignKeyID) include (ForeignKeyFiller)
);
go

insert [dbo].[Combo] select cast(HASHBYTES('MD5', str([value])) as tinyint), '-', '-' from GENERATE_SERIES(1, 30);

/*
	alter index IX_ForeignKey on [dbo].[Combo] rebuild;
--*/

exec [dbo].[p_IndexPhysicalStatsReport] '[dbo].[Combo]';

/*
	-- exec [dbo].[p_PageAllocationsReport] '[dbo].[Combo]';

	DBCC TRACEON(3604);

	DBCC PAGE('Experiment', 1, 227528, 3) WITH TABLERESULTS;

	select * from [dbo].[Combo] order by ForeignKeyID;
--*/

/*
	exec [dbo].[p_SlotArrayReport] '[dbo].[Combo]', 2; -- 2 means the nonclustered index.

	exec [dbo].[p_TransactionLogReport] '[dbo].[Combo]', 2; -- 2 means the nonclustered index.
--*/
