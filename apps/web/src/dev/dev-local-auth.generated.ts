// @generated from supabase/dev-personas.json — do not edit manually.
export const localAuthPersonas = [
  {
    "key": "emptyParticipant",
    "label": "Empty participant",
    "description": "Signed in with no course membership or access request."
  },
  {
    "key": "pendingParticipant",
    "label": "Pending participant",
    "description": "Has requested access to test course A."
  },
  {
    "key": "memberCourseA",
    "label": "Member · course A",
    "description": "Has active participant access to test course A only."
  },
  {
    "key": "memberCourseB",
    "label": "Member · course B",
    "description": "Has active participant access to test course B only."
  },
  {
    "key": "multiCourseParticipant",
    "label": "Multi-course participant",
    "description": "Has active participant access to multiple seeded courses, including hardware security."
  },
  {
    "key": "instructor",
    "label": "Instructor",
    "description": "Has instructor access to test course A."
  },
  {
    "key": "owner",
    "label": "Course owner",
    "description": "Owns the seeded test courses and can review requests."
  }
] as const;

export type LocalAuthPersona = (typeof localAuthPersonas)[number]["key"];
export type LocalAuthPersonaOption = (typeof localAuthPersonas)[number];
export interface LocalAuthPersonaRecord { email: string; userId: string; }

export const localAuthPersonaRecords: Record<LocalAuthPersona, LocalAuthPersonaRecord> = {
  "emptyParticipant": {
    "email": "empty-learner@local.ainigma",
    "userId": "50000000-0000-0000-0000-000000000003"
  },
  "pendingParticipant": {
    "email": "pending-learner@local.ainigma",
    "userId": "50000000-0000-0000-0000-000000000004"
  },
  "memberCourseA": {
    "email": "learner-a@local.ainigma",
    "userId": "50000000-0000-0000-0000-000000000002"
  },
  "memberCourseB": {
    "email": "learner-b@local.ainigma",
    "userId": "50000000-0000-0000-0000-000000000006"
  },
  "multiCourseParticipant": {
    "email": "learner-multi@local.ainigma",
    "userId": "50000000-0000-0000-0000-000000000007"
  },
  "instructor": {
    "email": "instructor@local.ainigma",
    "userId": "50000000-0000-0000-0000-000000000005"
  },
  "owner": {
    "email": "owner@local.ainigma",
    "userId": "50000000-0000-0000-0000-000000000001"
  }
};
