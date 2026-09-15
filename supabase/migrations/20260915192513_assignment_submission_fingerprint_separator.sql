SET local check_function_bodies = off;

CREATE OR REPLACE FUNCTION private.assignment_submission_fingerprint (
  p_pepper_key_id uuid,
  p_context       text,
  p_answer        text
)
  RETURNS bytea
  LANGUAGE sql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
BEGIN ATOMIC
 SELECT private.assignment_hmac_digest(p_pepper_key_id, ((p_context || chr(31)) || p_answer))
  AS assignment_hmac_digest;
END;
