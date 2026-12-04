begin;
\ir fixtures/toolkit.sql
select extensions.plan(1);

-- Workers reach PGMQ only through the domain RPCs that own each queue.
select t.schemas_used_only_by('{}', 'no audited role may use this schema', 'pgmq');

select * from extensions.finish();
rollback;
