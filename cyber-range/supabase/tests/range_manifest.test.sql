begin;
\ir ../../../supabase/tests/fixtures/toolkit.sql
select extensions.no_plan();

select t.remember('declaration', jsonb_build_object(
  'key', 'order-a', 'digest', repeat('a',64), 'points', 137, 'stages', '[
    {"id":"z","weight":7,"required":true,"flag":{"kind":"pure_random"}},
    {"id":"a_b-2","weight":3,"required":true,"flag":{"kind":"pure_random"}}
  ]'::jsonb)::text);
select t.remember('ingress', '{"max_concurrent_sessions":4,"bucket_capacity":12}');
select t.remember('contract', private.range_http_task(t.ref('declaration')::jsonb, '1.0.0',
  t.ref('ingress')::jsonb)::text);
select extensions.is(t.ref('contract')::jsonb->'points', '{"numerator":137,"denominator":1}'::jsonb,
  'the approval carries the declared maximum points');
select extensions.is(t.ref('contract')::jsonb->'stages', '[
  {"stage_key":"z","weight":7,"is_required":true,"stage_type":"generated_answer",
   "allow_generated_answer_reuse":true,"normalizer":"exact-v1","verifier_kind":"generated","max_answer_bytes":128},
  {"stage_key":"a_b-2","weight":3,"is_required":true,"stage_type":"generated_answer",
   "allow_generated_answer_reuse":true,"normalizer":"exact-v1","verifier_kind":"generated","max_answer_bytes":128}
]'::jsonb, 'pure_random yields the core generated verifier for each declared stage in source order');
select extensions.ok(private.range_valid_manifest('{
  "task_key":"legacy","task_version":"1.0.0","backend":"instance","category_key":"http",
  "points":{"numerator":100,"denominator":1},
  "stages":[{"stage_key":"flag","stage_type":"generated_answer","is_required":true,
    "weight":1,"allow_generated_answer_reuse":true,"normalizer":"exact-v1",
    "verifier_kind":"generated","max_answer_bytes":128}]
}', repeat('a',64)), 'earlier immutable single-stage approvals remain valid without an ingress policy');

select extensions.ok(private.range_valid_http_task(t.ref('contract')::jsonb || jsonb_build_object(
    'runner_limits', limits::jsonb)), 'runner limits accept ' || limits)
from unnest(array['{"memory_mib":6}', '{"cpu_percent":1}', '{"tmp_mib":2147483647}',
  '{"pids":1,"memory_mib":2147483647,"cpu_percent":200,"tmp_mib":1}']) as limits;
select extensions.ok(private.range_valid_http_task(t.ref('contract')::jsonb || jsonb_build_object(
    'runner_limits', limits::jsonb)) is false, 'runner limits reject ' || limits)
from unnest(array['null','{}','[]','{"memory_mib":5}','{"tmp_mib":0}','{"cpu_percent":0}',
    '{"pids":-1}','{"tmp_mib":2147483648}','{"cpu_percent":1.5}','{"pids":"1"}',
    '{"memory_mib":128,"cpu_percent":null}','{"memory_mib":128,"cpus":2}']) as limits;

select extensions.throws_ok(format('select private.range_http_task(%L, %L, %L)',
  candidate, '1.0.0', t.ref('ingress')), 'PT400', null, description)
from (select t.ref('declaration')::jsonb as task) fixture
cross join lateral (values
  (task - 'points', 'points are mandatory'),
  (task - 'stages', 'stages are mandatory'),
  (task #- '{stages,0,flag}', 'every stage must declare its flag'),
  (task #- '{stages,0,required}', 'required must be explicit'),
  (task #- '{stages,0,weight}', 'every stage must declare its weight'),
  (jsonb_set(task, '{stages,0,required}', 'false'), 'optional stages are unsupported'),
  (jsonb_set(task, '{stages,0,flag,kind}', '"fixed"'), 'unsupported flags cannot silently become generated answers'),
  (jsonb_set(task, '{stages,0,flag,answer}', '"unexpected"'), 'flag parameters cannot inject a verifier'),
  (jsonb_set(task, '{stages,0,id}', '"a_b-2"'), 'stage keys must be distinct'),
  (jsonb_set(task, '{points}', '0.5'), 'fractional points cannot be coerced into integers'),
  (jsonb_set(task, '{stages,0,weight}', '"3"'), 'numeric strings are invalid weights')
) bad(candidate, description);

-- A direct insert into the approval table must enforce the same limits.
select extensions.ok(private.range_valid_http_task(candidate) is false, description)
from (select t.ref('contract')::jsonb as task) fixture
cross join lateral (values
  (jsonb_set(task, '{points,numerator}', '0'), 'points must be positive'),
  (jsonb_set(task, '{points,numerator}', '1000001'), 'points are bounded'),
  (jsonb_set(task, '{points,denominator}', '2'), 'only integral maxima are supported'),
  (jsonb_set(task, '{stages}', '[]'), 'an empty stage list is invalid'),
  (jsonb_set(task, '{stages,0,stage_key}', '"a_b-2"'), 'duplicate stored stages are invalid'),
  (jsonb_set(task, '{stages,0,stage_key}', '"Bad"'), 'invalid stage names are rejected'),
  (jsonb_set(task, '{stages,0,stage_key}', to_jsonb(repeat('a',65))), 'stage names are bounded'),
  (jsonb_set(task, '{stages,0,weight}', '0'), 'weights must be positive'),
  (jsonb_set(task, '{stages,0,weight}', '1000001'), 'weights are bounded'),
  (jsonb_set(task, '{stages,0,weight}', '1.5'), 'stored weights must be integers'),
  (jsonb_set(task, '{sandbox_limits}', 'null'), 'sandbox limits cannot be null'),
  (jsonb_set(task, '{sandbox_limits}', '{"cpus":17}'), 'sandbox limits must satisfy the core contract'),
  (jsonb_set(task, '{stages,0,verifier_kind}', '"shared"'), 'only generated verification is allowed'),
  (jsonb_set(task, '{stages,0,allow_generated_answer_reuse}', 'false'), 'replacement requires managed reuse'),
  (jsonb_set(task, '{stages,0,shared_answer}', '"unexpected"'), 'approvals cannot store answer material')
) bad(candidate, description);

with counts as (
  select size, jsonb_agg(private.range_http_stage('s' || n, '1000000')) as stages
  from (values (64), (65)) sizes(size) cross join lateral generate_series(1, size) n group by size
)
select extensions.is(private.range_valid_http_task(jsonb_set(jsonb_set(t.ref('contract')::jsonb,
  '{points,numerator}', '1000000'), '{stages}', stages)), size = 64,
  format('approval limit at %s stages with maximum weights and points', size))
from counts;

select t.remember('pack', jsonb_build_array(
  t.ref('contract')::jsonb || jsonb_build_object('image_digest', repeat('a',64)),
  private.range_http_task(jsonb_build_object('key', 'order-b', 'digest', repeat('b',64),
    'points', 1, 'stages', jsonb_build_array(t.ref('declaration')::jsonb#>'{stages,0}')),
    '1.0.0', '{"max_concurrent_sessions":2,"bucket_capacity":9}')
      || jsonb_build_object('image_digest', repeat('b',64))
)::text);
select extensions.ok(private.range_valid_manifest(t.ref('pack')::jsonb, repeat('a',64)),
  'one manifest binds multiple independently selectable tasks');
select t.remember('root', encode(sha256(convert_to('order-a:' || repeat('a',64)
  || E'\norder-b:' || repeat('b',64) || E'\n', 'UTF8')), 'hex'));
select extensions.ok(private.range_valid_manifest(t.ref('pack')::jsonb, t.ref('root')),
  'a prepared release binds the sorted task fingerprints');
select extensions.ok(private.range_valid_manifest(jsonb_build_array(
    t.ref('pack')::jsonb->1, t.ref('pack')::jsonb->0), t.ref('root')),
  'reordering the selection preserves a prepared release');
select extensions.ok(not private.range_valid_manifest(jsonb_set(
    t.ref('pack')::jsonb, '{1,image_digest}', to_jsonb(repeat('c',64))), t.ref('root')),
  'a different task image cannot reuse a prepared release hash');
select extensions.ok(not private.range_valid_manifest('[]', repeat('a',64)),
  'an empty release cannot be approved');
select extensions.ok(not private.range_valid_manifest(t.ref('pack')::jsonb, repeat('b',64)),
  'the primary artifact must match the first ordered task');
select extensions.ok(not private.range_valid_manifest(t.ref('pack')::jsonb || t.ref('pack')::jsonb, repeat('a',64)),
  'a release cannot contain duplicate task keys');
select extensions.ok(not private.range_valid_manifest(t.ref('pack')::jsonb #- '{1,image_digest}', repeat('a',64)),
  'each task must have an approved image');
select extensions.ok(private.range_valid_manifest(
  jsonb_set(t.ref('pack')::jsonb, '{1,ingress_policy,bucket_capacity}', '40'), repeat('a',64)),
  'an approval can configure ingress within the core budget');
select extensions.ok(not private.range_valid_manifest(
  jsonb_set(t.ref('pack')::jsonb, '{1,ingress_policy,bucket_capacity}', '61'), repeat('a',64)),
  'the ingress policy cannot exceed the core budget');
select extensions.ok(private.range_valid_manifest(
  jsonb_set(t.ref('pack')::jsonb, '{1,ingress_policy,rate_limit_enabled}', 'false'), repeat('a',64)),
  'an approval can disable ingress rate limits');
select extensions.ok(private.range_valid_manifest(
  jsonb_set(t.ref('pack')::jsonb, '{1,ingress_policy,refill_tokens}', '60'), repeat('a',64)),
  'an approval can configure ingress refill limits');
select extensions.ok(not private.range_valid_manifest(
  jsonb_set(t.ref('pack')::jsonb, '{1,ingress_policy,refill_tokens}', '61'), repeat('a',64)),
  'the ingress refill policy cannot exceed the core budget');
select extensions.ok(not private.range_valid_manifest(
  jsonb_set(t.ref('pack')::jsonb, '{1,ingress_policy,rate_limit_enabled}', '"true"'), repeat('a',64)),
  'the ingress rate-limit switch must be boolean');
select extensions.ok(not private.range_valid_manifest(
  jsonb_set(t.ref('pack')::jsonb, '{1,ingress_policy,route}', '"/internal"'), repeat('a',64)),
  'application routing cannot become an ingress policy');

select * from extensions.finish();
rollback;
