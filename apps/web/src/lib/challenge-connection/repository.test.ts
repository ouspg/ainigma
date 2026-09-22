import { describe, expect, it } from "vite-plus/test";
import {
  loadAssignmentLabStatus,
  loadChallengeConnectionStatus,
  requestAssignmentLab,
  revealChallengeTicket,
  rotateChallengeTicket,
} from "./repository";

const assignmentId = "70000000-0000-4000-8000-000000000001";
const ticket = `ain1_${"A".repeat(43)}`;

function fakeSupabase(responses: Readonly<Record<string, unknown>>) {
  const calls: Array<{ name: string; args: unknown }> = [];
  return {
    calls,
    rpc(name: string, args?: unknown) {
      calls.push({ name, args });
      return Promise.resolve({ data: responses[name], error: null });
    },
  };
}

describe("challenge connection RPC adapter", () => {
  it("maps the learner-safe lab lifecycle and requests generation idempotently", async () => {
    const supabase = fakeSupabase({
      get_my_assignment_lab_status: [
        {
          assignment_id: assignmentId,
          assignment_key: "packet-triage",
          assignment_version: "1.0.0",
          lab_state: "building",
          generation_id: "70000000-0000-4000-8000-000000000002",
          instance_id: null,
          requested_at: "2026-09-22T10:00:00Z",
          failure_code: null,
          support_reference: null,
        },
      ],
      request_assignment_generation: [
        {
          assignment_id: assignmentId,
          assignment_version: "1.0.0",
          backend: "vm",
          generation_id: "70000000-0000-4000-8000-000000000002",
        },
      ],
    });

    await expect(loadAssignmentLabStatus(supabase as never, assignmentId)).resolves.toMatchObject({
      assignmentId,
      state: "building",
      instanceId: null,
    });
    await expect(
      requestAssignmentLab(supabase as never, assignmentId, "1.0.0", "lab-request-0001"),
    ).resolves.toBeUndefined();
    expect(supabase.calls).toEqual([
      { name: "get_my_assignment_lab_status", args: { p_assignment_id: assignmentId } },
      {
        name: "request_assignment_generation",
        args: {
          p_assignment_id: assignmentId,
          p_assignment_version: "1.0.0",
          p_idempotency_key: "lab-request-0001",
        },
      },
    ]);
  });

  it("filters account status to the assignment already authorized by the route", async () => {
    const supabase = fakeSupabase({
      get_my_challenge_connection_status: [
        {
          assignment_id: assignmentId,
          assignment_key: "packet-triage",
          vm_state: "ready",
          connection_host: "challenge.example.test",
          connection_port: 31_337,
          challenge_enabled: true,
          max_concurrent_sessions: 2,
          remaining_admissions: 5,
          retry_at: null,
          session_duration_seconds: 900,
          idle_timeout_seconds: 120,
          max_input_bytes: 1_048_576,
          max_output_bytes: 2_097_152,
          last_outcome: null,
          last_outcome_at: null,
        },
      ],
    });
    await expect(loadChallengeConnectionStatus(supabase as never, assignmentId)).resolves.toEqual(
      expect.objectContaining({
        assignmentId,
        connectionHost: "challenge.example.test",
        connectionPort: 31_337,
      }),
    );
    expect(supabase.calls).toEqual([
      { name: "get_my_challenge_connection_status", args: undefined },
    ]);
  });

  it("keeps reveal and expected-generation rotation as distinct RPCs", async () => {
    const row = {
      ticket,
      generation: 2,
      created_at: "2026-09-19T10:00:00Z",
      rotated_at: "2026-09-19T11:00:00Z",
    };
    const supabase = fakeSupabase({
      get_my_challenge_ticket: [row],
      rotate_my_challenge_ticket: [row],
    });
    await expect(revealChallengeTicket(supabase as never)).resolves.toMatchObject({ ticket });
    await expect(rotateChallengeTicket(supabase as never, 1)).resolves.toMatchObject({
      ticket,
      generation: 2,
    });
    expect(supabase.calls).toEqual([
      { name: "get_my_challenge_ticket", args: undefined },
      { name: "rotate_my_challenge_ticket", args: { p_expected_generation: 1 } },
    ]);
  });
});
