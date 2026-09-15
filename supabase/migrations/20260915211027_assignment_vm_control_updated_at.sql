ALTER TABLE "private"."assignment_vm_control_operations"
  ADD COLUMN "updated_at" timestamp WITH time zone NOT NULL DEFAULT clock_timestamp();
