CREATE UNIQUE INDEX assignment_generation_outputs_download_object_ref_key ON private.assignment_generation_outputs USING btree (object_ref)
  WHERE (output_kind = 'download'::private.assignment_generation_output_kind);
