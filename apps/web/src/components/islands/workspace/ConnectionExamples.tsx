import { VStack } from "@astryxdesign/core/Stack";
import { Table, TableBody, TableCell, TableRow } from "@astryxdesign/core/Table";
import { Heading, Text } from "@astryxdesign/core/Text";
import { challengeConnectionExamples } from "../../../lib/assignment-workspace/examples";
import type { WorkspaceCopy } from "../../../lib/assignment-workspace/display";

interface Props {
  host: string;
  port: number;
  copy: WorkspaceCopy;
}

/** Connection commands for a ready lab. They reference the ticket by variable, never inline. */
export default function ConnectionExamples({ host, port, copy }: Props) {
  const { connectionErrors } = copy;
  return (
    <VStack gap={4}>
      <Heading level={4}>{copy.connectionExamples}</Heading>
      <Text type="supporting" color="secondary">
        {copy.connectionExamplesIntro}
      </Text>
      {challengeConnectionExamples(host, port).map((example) => (
        <VStack gap={2} key={example.label}>
          <Text type="body" weight="medium">
            {example.label}
          </Text>
          <pre className="challenge-connection-command">
            <code>{example.command}</code>
          </pre>
          <Text type="supporting" color="secondary">
            {copy.connectionExampleNotes[example.note]}
          </Text>
        </VStack>
      ))}
      <VStack gap={2}>
        <Heading level={5}>{copy.connectionErrorsHeading}</Heading>
        <Table className="challenge-connection-errors" density="compact" dividers="rows">
          <TableBody>
            {[
              connectionErrors.unauthorized,
              connectionErrors.restricted,
              connectionErrors.busy,
              connectionErrors.unavailable,
            ].map((error) => (
              <TableRow key={error.code}>
                <TableCell>
                  <Text size="xsm" type="code">
                    {error.code}
                  </Text>
                </TableCell>
                <TableCell>
                  <Text color="secondary" size="xsm">
                    {error.description}
                  </Text>
                </TableCell>
              </TableRow>
            ))}
          </TableBody>
        </Table>
      </VStack>
    </VStack>
  );
}
