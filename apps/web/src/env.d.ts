/// <reference types="astro/client" />

import type { StudentProfile } from "./lib/learning/types";
import type {
  AvailableCourseOffering,
  CourseAccessState,
  CourseMembership,
} from "./lib/auth/course-access";
import type { RequestPipelineState } from "./lib/middleware/request-state";

declare global {
  namespace App {
    interface Locals {
      requestPipeline?: RequestPipelineState;
      traceId?: string;
      userId?: string;
      profile?: StudentProfile;
      courseMemberships?: CourseMembership[];
      courseAccessState?: CourseAccessState;
      availableCourseOffering?: AvailableCourseOffering;
      availableCourseOfferings?: AvailableCourseOffering[];
    }
  }
}

export {};
