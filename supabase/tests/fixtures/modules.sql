-- Which schema modules this database loads. Ainigma's database loads the
-- teaching module and the range database does not. Whole-database manifests
-- add the teaching rows only when the module is there; a teaching_ suite
-- assumes it. Use it as `\if :teaching_module`.
select pg_catalog.to_regclass('private.track_external_groups') is not null as teaching_module \gset
