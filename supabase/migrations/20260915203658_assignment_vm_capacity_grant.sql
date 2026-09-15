ALTER TABLE "private"."assignment_vm_capacity"
  DROP CONSTRAINT "assignment_vm_capacity_lifetime_check";

ALTER TABLE "private"."assignment_vm_capacity"
  DROP CONSTRAINT "assignment_vm_capacity_provisioning_limit_check";

ALTER TABLE "private"."assignment_vm_capacity"
  ADD CONSTRAINT "assignment_vm_capacity_lifetime_check"
    CHECK
    (((((max_lifetime_seconds)::integer >= 60) AND ((max_lifetime_seconds)::integer <= 7200)) AND (((max_absolute_lifetime_seconds)::integer >= 60) AND
    ((max_absolute_lifetime_seconds)::integer <= 7200)) AND ((max_lifetime_seconds)::integer <= (max_absolute_lifetime_seconds)::integer)));

ALTER TABLE "private"."assignment_vm_capacity"
  ADD CONSTRAINT "assignment_vm_capacity_provisioning_limit_check"
    CHECK
    (((((max_concurrent_provisioning)::integer >= 1) AND ((max_concurrent_provisioning)::integer <= 20)) AND ((max_concurrent_provisioning)::integer <=
    (global_resource_limit)::integer)));

REVOKE ALL ON TABLE "private"."assignment_vm_capacity" FROM "ainigma_function_owner";

GRANT INSERT, SELECT, UPDATE ON TABLE "private"."assignment_vm_capacity" TO "ainigma_function_owner";
