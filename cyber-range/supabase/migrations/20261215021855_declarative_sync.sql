ALTER TABLE "private"."prebuilt_task_images"
  DROP CONSTRAINT "prebuilt_task_images_image_ref_check";

ALTER TABLE "private"."prebuilt_task_images"
  ADD CONSTRAINT "prebuilt_task_images_image_ref_check"
    CHECK (((char_length(image_ref) <= 2048) AND (image_ref ~ '^file:///([a-zA-Z0-9_-][a-zA-Z0-9._-]*/)*[a-zA-Z0-9_-][a-zA-Z0-9._-]*$'::text)));
