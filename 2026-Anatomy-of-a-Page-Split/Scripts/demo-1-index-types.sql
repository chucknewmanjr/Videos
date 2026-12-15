use [PresidentialElections];
go

select *
from sys.indexes;

select OBJECT_SCHEMA_NAME(object_id) + '.' + OBJECT_NAME(object_id), *
from sys.indexes
where OBJECT_SCHEMA_NAME(object_id) <> 'sys';


