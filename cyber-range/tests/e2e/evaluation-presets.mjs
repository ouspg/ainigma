import assert from "node:assert/strict";
import { randomUUID } from "node:crypto";
import { rangeOrigin } from "./range-http.mjs";

const firstModel = "Test model (Test provider)";
const secondModel = "Test model 2 (Test provider)";

async function postFromButton(page, path, button) {
  const [response] = await Promise.all([
    page.waitForResponse(
      (reply) => new URL(reply.url()).pathname === path && reply.request().method() === "POST",
    ),
    button.click(),
  ]);
  assert.equal(response.status(), 200, `POST ${path} failed`);
  return response.json();
}

async function assertEditor(page, modelLabel, configuration) {
  await page
    .locator("#evaluation-model option:checked")
    .filter({ hasText: modelLabel })
    .waitFor({ state: "attached" });
  assert.equal(
    await page.locator("#evaluation-harness option:checked").textContent(),
    "Ainigma custom harness (ACP v2)",
  );
  assert.equal(
    await page.locator("#evaluation-tool-calling option:checked").textContent(),
    "OpenAI Chat Completions tools",
  );
  assert.equal(
    await page.locator("#evaluation-repetitions").inputValue(),
    String(configuration.repetitions),
  );
  assert.equal(
    await page.locator("#evaluation-timeout").inputValue(),
    String(configuration.timeout_seconds),
  );
  assert.equal(
    await page.locator("#evaluation-iteration-limit").inputValue(),
    String(configuration.iteration_limit ?? ""),
  );
  assert.equal(
    await page.locator("#evaluation-show-stage-count").isChecked(),
    configuration.show_stage_count,
  );
}

function runner(configuration) {
  return { configuration, max_parallel_challenges: 1, max_parallel_repetitions: 1 };
}

async function selectAgent(page, id) {
  const agent = page.locator("#evaluation-agent:enabled");
  const more = page.locator("#evaluation-more-agents");
  for (let attempt = 0; attempt < 3; attempt++) {
    await agent.waitFor();
    if (await agent.locator(`option[value="${id}"]`).count()) {
      await agent.selectOption(id);
      return;
    }
    if (attempt === 2 || !(await more.isVisible())) break;
    await more.click();
  }
  assert.fail(`Agent ${id} is missing from the first three option pages`);
}

export async function verifyEvaluationPresets(page, operator, original, taskId) {
  const { agent_id, evaluation_id, release_id, configurations } = original;
  const [first, second] = configurations;
  const agent = page.locator("#evaluation-agent");
  const release = page.locator("#evaluation-release");
  const task = page.locator(`#evaluation-tasks input[value="${taskId}"]`);
  const rows = page.locator("#evaluation-configurations > li");
  const timeout = page.locator("#evaluation-timeout");
  const repetitions = page.locator("#evaluation-repetitions");

  const history = page.locator("#evaluation-history-list li").filter({
    has: page.locator(`a[href="#evaluations/${evaluation_id}"]`),
  });
  await history.waitFor();
  assert.ok(original.operator_name && (await history.innerText()).includes(original.operator_name));
  const historyScope = page.locator("#evaluation-history-scope");
  const historyOperator = page.locator("#evaluation-history-operator");
  await historyScope.selectOption("mine");
  await history.waitFor();
  assert.equal(await historyOperator.isDisabled(), true);
  await historyScope.selectOption("all");
  await historyOperator.selectOption(original.operator_id);
  await history.waitFor();
  await page.locator("#evaluation-history-clear").click();
  await history.waitFor();
  const search = page.locator("#evaluation-history-search");
  await search.fill(`missing-${evaluation_id}`);
  await history.waitFor({ state: "hidden" });
  await search.fill(evaluation_id);
  await page.locator("#evaluation-history-status").selectOption(original.status);
  await history.waitFor();
  const labels = await history.locator(".evaluation-engine").textContent();
  for (const { model, harness } of configurations)
    assert.ok(labels.includes(model + " / " + harness));
  await history.getByRole("link").click();
  // A transient read failure must never default a rerun to the newer release.
  await page.route("**/v1/releases", (route) => route.abort(), { times: 1 });
  await page.locator("#evaluation-rerun").click();
  await page.waitForURL(/#evaluations\/new$/);
  await page.locator('#evaluation-release-message[data-tone="error"]').waitFor();
  assert.equal(await page.locator("#evaluation-submit").isDisabled(), true);
  await page.locator("#evaluation-options-refresh").click();
  await page.locator("#evaluation-agent:enabled").waitFor();
  await page.locator("#evaluation-submit:enabled").waitFor();
  await rows.nth(1).waitFor();
  assert.deepEqual(await rows.locator("strong").allTextContents(), [
    `1. ${first.model}`,
    `2. ${second.model}`,
  ]);
  await assertEditor(page, firstModel, first);
  await page.locator("#evaluation-model").selectOption({ label: secondModel });
  assert.equal(await page.locator("#evaluation-submit").isDisabled(), true);
  assert.equal(await page.locator("#evaluation-add").isDisabled(), true);
  assert.equal(await release.inputValue(), release_id);
  assert.equal(await agent.inputValue(), agent_id);
  assert.deepEqual(
    await page
      .locator("#evaluation-tasks input:checked")
      .evaluateAll((choices) => choices.map((choice) => choice.value)),
    [taskId],
  );

  await rows.nth(1).getByRole("button", { name: /^Edit/ }).click();
  await assertEditor(page, secondModel, second);
  const edited = {
    ...second,
    timeout_seconds: 45,
    repetitions: 2,
    iteration_limit: 3,
    show_stage_count: false,
  };
  await timeout.fill(String(edited.timeout_seconds));
  await repetitions.fill(String(edited.repetitions));
  await page.locator("#evaluation-advanced > summary").click();
  await page.locator("#evaluation-iteration-limit").fill(String(edited.iteration_limit));
  await page.locator("#evaluation-show-stage-count").uncheck();
  await page.locator("#evaluation-replace").click();
  assert.match(await page.locator("#evaluation-total").textContent(), /3 trials planned/);
  await rows.first().getByRole("button", { name: /^Edit/ }).click();
  await assertEditor(page, firstModel, first);
  await rows.nth(1).getByRole("button", { name: /^Edit/ }).click();
  await assertEditor(page, secondModel, edited);
  const remove = rows.first().getByRole("button", { name: /^Remove/ });
  await timeout.fill("39");
  await remove.click();
  assert.equal(await timeout.inputValue(), "39", "Removing a different row discarded the edit");
  await timeout.fill(String(edited.timeout_seconds));
  await remove.click();
  assert.equal(await rows.count(), 0);
  assert.match(await page.locator("#evaluation-total").textContent(), /2 trials planned/);
  await assertEditor(page, secondModel, edited);

  await postFromButton(page, `/v1/agents/${agent_id}/runner`, page.locator("#evaluation-save"));
  const { agent: saved } = await operator(`agents/${agent_id}`);
  assert.deepEqual(saved.runner, runner(edited));
  assert.ok(saved.runner_revision, "Saved agent is missing its runner revision");

  const variant = { ...edited, model: first.model, timeout_seconds: 40 };
  await page.locator("#evaluation-model").selectOption({ label: firstModel });
  await timeout.fill(String(variant.timeout_seconds));
  await page.locator("#evaluation-save-as").click();
  const dialog = page.locator("#evaluation-new-agent");
  const name = "preset-" + randomUUID();
  await dialog.locator("#evaluation-name").fill(name);
  const { agent_id: variantId } = await postFromButton(
    page,
    "/v1/agents",
    dialog.getByRole("button", { name: "Save agent" }),
  );
  try {
    await dialog.waitFor({ state: "hidden" });
    await agent.locator(`option[value="${variantId}"]:checked`).waitFor({ state: "attached" });
    assert.equal(await agent.inputValue(), variantId);
    const { agent: created, keys } = await operator(`agents/${variantId}`);
    assert.equal(created.name, name);
    assert.deepEqual(created.runner, runner(variant));
    assert.deepEqual(keys, [], "Saving a new agent must not issue an access key");

    await page.reload();
    await selectAgent(page, variantId);
    await assertEditor(page, firstModel, variant);
    await timeout.fill("35");
    await page.locator("#evaluation-restore").click();
    await assertEditor(page, firstModel, variant);

    // Simulate another signed-in tab editing the same saved configuration.
    const updated = { ...variant, timeout_seconds: 41 };
    await operator(`agents/${variantId}/runner`, {
      expected_revision: created.runner_revision,
      runner: runner(updated),
    });
    await timeout.fill("36");
    await page.route("**/v1/agents", (route) => route.abort(), { times: 1 });
    await page.locator("#evaluation-options-refresh").click();
    await page.locator('#evaluation-agent-message[data-tone="error"]').waitFor();
    await page.locator("#evaluation-options-refresh").click();
    await page.getByText(/Saved settings changed/).waitFor();
    assert.equal(await timeout.inputValue(), "36");
    assert.equal(await page.locator("#evaluation-save").isDisabled(), true);
    await page.locator("#evaluation-restore").click();
    await assertEditor(page, firstModel, updated);

    await page.goto(`${rangeOrigin()}/#agents/${agent_id}`);
    await page.locator("#agent-configure").click();
    await page.waitForURL(/#evaluations\/new$/);
    await assertEditor(page, secondModel, edited);
    assert.equal(await agent.inputValue(), agent_id);
    assert.equal(await rows.count(), 0);
    await selectAgent(page, variantId);
    await assertEditor(page, firstModel, updated);

    // The test runner only claims trials when explicitly invoked by this suite.
    await release.selectOption(release_id);
    await task.check();
    const launch = { ...variant, timeout_seconds: 39 };
    await timeout.fill(String(launch.timeout_seconds));
    const queued = await postFromButton(
      page,
      "/v1/evaluations",
      page.locator("#evaluation-submit"),
    );
    const queuedPath = `evaluations/${queued.evaluation_id}`;
    try {
      await page.waitForURL((url) => url.hash === `#${queuedPath}`);
      const snapshot = await operator(queuedPath);
      assert.deepEqual(snapshot.configurations, [launch]);
      assert.equal(snapshot.agent_id, variantId);
      assert.equal(snapshot.release_id, release_id);
      assert.equal(snapshot.max_parallel_challenges, 1);
      assert.equal(snapshot.max_parallel_repetitions, 1);
      assert.deepEqual(
        snapshot.trials.map((trial) => [trial.task_id, trial.status, trial.run_id]),
        Array.from({ length: launch.repetitions }, () => [taskId, "queued", null]),
      );
    } finally {
      await operator("evaluations/cancel", queued);
    }
    assert.equal((await operator(queuedPath)).status, "cancelled");
    assert.deepEqual((await operator(`agents/${variantId}`)).agent.runner, runner(updated));
    assert.deepEqual(await operator(`evaluations/${evaluation_id}`), original);
  } finally {
    await operator("agents/disable", { agent_id: variantId });
  }
}
