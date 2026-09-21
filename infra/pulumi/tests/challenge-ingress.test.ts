import assert from "node:assert/strict";
import test from "node:test";
import { resolveChallengeIngressGates } from "../src/challenge-ingress.ts";

void test("challenge ingress gates support a private-only pilot", () => {
  assert.deepEqual(resolveChallengeIngressGates(false, true), {
    publicEnabled: false,
    workerEnabled: true,
  });
});

void test("the public gate implies the private gate for legacy stacks", () => {
  assert.deepEqual(resolveChallengeIngressGates(true, undefined), {
    publicEnabled: true,
    workerEnabled: true,
  });
});

void test("the public gate cannot bypass a deliberately closed private hop", () => {
  assert.throws(
    () => resolveChallengeIngressGates(true, false),
    /requires challengeWorkerIngressEnabled/,
  );
});
