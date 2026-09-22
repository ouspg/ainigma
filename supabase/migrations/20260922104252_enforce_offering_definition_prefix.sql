ALTER TABLE "public"."courses"
  ADD CONSTRAINT "courses_offering_key_definition_prefix_check" CHECK ((offering_key ~ (('^'::text || course_definition_key) || '-[a-z0-9]+(-[a-z0-9]+)*$'::text)));

COMMENT ON COLUMN "public"."courses"."offering_key" IS 'Globally unique immutable key for one term, cohort, or operational course space. It is namespaced as <course_definition_key>-<instance>.';
