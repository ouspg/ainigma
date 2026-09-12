export type CommandOperationEvent =
  | {
      readonly kind: "operation.started";
      readonly operation: string;
      readonly label: string;
      readonly completed: number;
      readonly total: number;
    }
  | {
      readonly kind: "operation.completed";
      readonly operation: string;
      readonly label: string;
      readonly completed: number;
      readonly total: number;
      readonly elapsedMilliseconds: number;
    }
  | {
      readonly kind: "operation.summary";
      readonly operation: string;
      readonly total: number;
      readonly concurrency: number;
      readonly elapsedMilliseconds: number;
      readonly workMilliseconds: number;
    };

export type CommandReporter = {
  readonly report: (event: CommandOperationEvent) => void;
};
