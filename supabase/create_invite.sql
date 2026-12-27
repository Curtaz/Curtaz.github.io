-- Run only AFTER schema.sql. The result is the invite code: copy it privately.
-- Every execution creates another valid code. Do not commit the result.
with generated as (
  select encode(extensions.gen_random_bytes(18), 'hex') as code
), saved as (
  insert into public.invite_tokens(code_hash)
  select encode(extensions.digest(convert_to(code, 'UTF8'), 'sha256'), 'hex')
  from generated
  returning code_hash
)
select generated.code as invite_code
from generated join saved on saved.code_hash =
  encode(extensions.digest(convert_to(generated.code, 'UTF8'), 'sha256'), 'hex');
