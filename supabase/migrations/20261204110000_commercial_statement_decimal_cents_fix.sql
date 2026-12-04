BEGIN;

CREATE OR REPLACE FUNCTION public.commercial_statement_safe_cents(
  p_value text,
  p_allow_negative boolean,
  p_field text
) RETURNS bigint
LANGUAGE plpgsql
IMMUTABLE
SET search_path = ''
AS $safe_cents$
DECLARE
  v_text text := btrim(COALESCE(p_value, ''));
  v_unsigned text;
  v_whole text;
  v_fraction text;
  v_fraction_cents numeric;
  v_cents numeric;
BEGIN
  IF v_text !~ '^-?[0-9]+(\.[0-9]{1,2})?$' THEN
    RAISE EXCEPTION 'STATEMENT_AMOUNT_INVALID:%', p_field
      USING ERRCODE = '22023';
  END IF;
  IF v_text LIKE '-%' AND NOT p_allow_negative THEN
    RAISE EXCEPTION 'STATEMENT_AMOUNT_INVALID:%', p_field
      USING ERRCODE = '22023';
  END IF;
  v_unsigned := CASE WHEN v_text LIKE '-%' THEN substr(v_text, 2) ELSE v_text END;
  v_whole := split_part(v_unsigned, '.', 1);
  v_fraction := split_part(v_unsigned, '.', 2);
  v_fraction_cents := CASE
    WHEN length(v_fraction) = 1 THEN (v_fraction || '0')::numeric
    WHEN length(v_fraction) = 2 THEN v_fraction::numeric
    ELSE 0
  END;
  v_cents := v_whole::numeric * 100 + v_fraction_cents;
  IF v_cents > 9007199254740991 THEN
    RAISE EXCEPTION 'STATEMENT_AMOUNT_OUT_OF_RANGE:%', p_field
      USING ERRCODE = '22003';
  END IF;
  RETURN (CASE WHEN v_text LIKE '-%' THEN -v_cents ELSE v_cents END)::bigint;
EXCEPTION
  WHEN numeric_value_out_of_range OR invalid_text_representation THEN
    RAISE EXCEPTION 'STATEMENT_AMOUNT_OUT_OF_RANGE:%', p_field
      USING ERRCODE = '22003';
END;
$safe_cents$;

REVOKE ALL ON FUNCTION public.commercial_statement_safe_cents(text, boolean, text)
  FROM PUBLIC, anon, authenticated;

COMMIT;
