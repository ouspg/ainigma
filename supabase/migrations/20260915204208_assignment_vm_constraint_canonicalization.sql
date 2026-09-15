ALTER TABLE "private"."assignment_vm_capacity"
  DROP CONSTRAINT "assignment_vm_capacity_lifetime_check";

ALTER TABLE "private"."assignment_vm_capacity"
  ADD CONSTRAINT "assignment_vm_capacity_lifetime_check"
    CHECK
    ((((max_lifetime_seconds)::integer >= 60) AND ((max_lifetime_seconds)::integer <= 7200) AND ((max_absolute_lifetime_seconds)::integer >= 60) AND
    ((max_absolute_lifetime_seconds)::integer <= 7200) AND ((max_lifetime_seconds)::integer <= (max_absolute_lifetime_seconds)::integer)));
