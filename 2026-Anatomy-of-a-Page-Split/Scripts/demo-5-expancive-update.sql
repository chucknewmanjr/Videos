use [Experiment];
go

create or alter proc #p_index_physical_stats as
	select round(avg_page_space_used_in_percent, 1) as Fullness, page_count, record_count
	from sys.dm_db_index_physical_stats(db_id(), object_id('[dbo].[Order]'), 1, 1, 'DETAILED')
	where index_level = 0;
go

drop table if exists [dbo].[Order];
go

create table [dbo].[Order] (
	OrderID int not null identity constraint PK_Order primary key clustered,
	ClientID int not null,
	[Status] varchar(50) not null, -- Pending, Shipped, Delivered
	CreatedBy varchar(50) not null,
	CreateTime datetime2(2) not null,
	ModifiedBy varchar(50) null,
	ModifyTime datetime2(2) null
);
go

insert [dbo].[Order] (ClientID, [Status], CreatedBy, CreateTime)
select ABS(CHECKSUM([value] / 1e9)) % 1000
	, 'Pending'
	, 'Me'
	, SYSDATETIME()
from generate_series(1, 10000);

select top 5 * from [dbo].[Order]

exec #p_index_physical_stats;

update top (1000) [dbo].[Order] set [Status] = 'Delivered'

exec #p_index_physical_stats;

alter index all on [dbo].[Order] rebuild;

exec #p_index_physical_stats;

update top (1000) [dbo].[Order] set ModifiedBy = 'Me', ModifyTime = SYSDATETIME();

exec #p_index_physical_stats;






