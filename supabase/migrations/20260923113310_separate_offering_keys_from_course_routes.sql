ALTER TABLE "public"."courses"
  DROP CONSTRAINT "courses_offering_key_definition_prefix_check";

CREATE UNIQUE INDEX courses_route_key_unique ON public.courses USING btree ((((course_definition_key || '-'::text) || offering_key)));

COMMENT ON COLUMN "public"."courses"."offering_key" IS 'Globally unique immutable key for one term, cohort, or operational course space. Web routes append it to the course definition key; the stored value stays separate.';
