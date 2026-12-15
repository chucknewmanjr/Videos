use [Experiment];
go

drop table if exists [dbo].[Combo];
go

create table [dbo].[Combo] (
	ComboID int not null identity constraint PK_Combo primary key clustered,
	ForeignKeyID int not null index IX_ForeignKey,
	RowFiller char(807) NOT NULL
);
go

insert [dbo].[Combo] select [value], '-' from GENERATE_SERIES(1, 300);

select RowFiller
from [dbo].[Combo]
where ForeignKeyID = 16;


