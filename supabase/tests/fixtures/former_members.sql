-- People who used to have access to offering A. Every boundary assertion tries
-- them, so access that survives a revocation or suspension fails by default.
select t.new_person(former.key),
  t.act('ainigma_maintenance', pg_catalog.format(
    'select private.add_offering_membership(t.offering_id(''a''), t.profile(%1$L), ''participant'','
    ' t.profile(''owner''), ''test world'')', former.key
  )),
  t.act('ainigma_maintenance', pg_catalog.format(
    'select private.transition_offering_membership(t.offering_id(''a''), t.profile(%1$L), ''participant'','
    ' %2$L, t.profile(''owner''), ''test world'')', former.key, former.status
  ))
from (values ('revokedParticipant', 'revoked'), ('suspendedParticipant', 'suspended')) as former(key, status);
