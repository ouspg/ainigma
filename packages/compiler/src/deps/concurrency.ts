type Indexed<Value> = { readonly index: number; readonly value: Value };

export type ConcurrentWorkEvent<Value, Result> =
  | {
      readonly kind: "work.started";
      readonly value: Value;
      readonly index: number;
      readonly total: number;
    }
  | {
      readonly kind: "work.completed";
      readonly value: Value;
      readonly result: Result;
      readonly index: number;
      readonly total: number;
      readonly elapsedMilliseconds: number;
    };

export type ConcurrentWorkSummary = {
  readonly concurrency: number;
  readonly itemCount: number;
  readonly elapsedMilliseconds: number;
  readonly workMilliseconds: number;
};

export type ConcurrentWorkResult<Result> = {
  readonly results: readonly Result[];
  readonly summary: ConcurrentWorkSummary;
};

export async function mapWithConcurrency<Value, Result>(
  values: readonly Value[],
  concurrency: number,
  map: (value: Value, index: number) => Promise<Result>,
  report?: (event: ConcurrentWorkEvent<Value, Result>) => void,
): Promise<ConcurrentWorkResult<Result>> {
  if (!Number.isSafeInteger(concurrency) || concurrency < 1) {
    throw new RangeError("Concurrency must be a positive safe integer.");
  }
  const queue: Indexed<Value>[] = values.map((value, index) => ({ index, value }));
  const results = new Map<number, Result>();
  const startedAt = performance.now();
  let workMilliseconds = 0;
  const worker = async (): Promise<void> => {
    for (;;) {
      const job = queue.shift();
      if (job === undefined) return;
      report?.({ kind: "work.started", ...job, total: values.length });
      const workStartedAt = performance.now();
      const result = await map(job.value, job.index);
      const elapsedMilliseconds = performance.now() - workStartedAt;
      workMilliseconds += elapsedMilliseconds;
      results.set(job.index, result);
      report?.({
        kind: "work.completed",
        ...job,
        result,
        total: values.length,
        elapsedMilliseconds,
      });
    }
  };
  await Promise.all(Array.from({ length: Math.min(concurrency, values.length) }, worker));
  return {
    results: [...results.entries()]
      .sort(([left], [right]) => left - right)
      .map(([, result]) => result),
    summary: {
      concurrency,
      itemCount: values.length,
      elapsedMilliseconds: performance.now() - startedAt,
      workMilliseconds,
    },
  };
}
