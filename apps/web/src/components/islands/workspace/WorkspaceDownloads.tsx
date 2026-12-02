import { Button } from "@astryxdesign/core/Button";
import { HStack, StackItem, VStack } from "@astryxdesign/core/Stack";
import { Heading, Text } from "@astryxdesign/core/Text";
import type { TaskDownload } from "../../../lib/task-workspace/contract";
import { formatBytes, formatCopy, type WorkspaceCopy } from "../../../lib/task-workspace/display";

interface Props {
  downloads: readonly TaskDownload[];
  copy: WorkspaceCopy;
}

/** Files generated for this participant. Each link is a short-lived, authorized download. */
export default function WorkspaceDownloads({ downloads, copy }: Props) {
  return (
    <VStack gap={3}>
      <Heading level={4}>{copy.generatedFiles}</Heading>
      {downloads.map((download) => (
        <HStack gap={3} key={download.outputId} vAlign="center">
          <StackItem size="fill">
            <VStack gap={0.5}>
              <Text type="body" weight="medium">
                {download.downloadName}
              </Text>
              <Text type="supporting" color="secondary">
                {download.mediaType} · {formatBytes(download.sizeBytes)}
              </Text>
            </VStack>
          </StackItem>
          <StackItem size="static">
            <Button
              href={download.href}
              label={formatCopy(copy.downloadFile, { filename: download.downloadName })}
              size="sm"
              variant="secondary"
            >
              {copy.downloadButton}
            </Button>
          </StackItem>
        </HStack>
      ))}
    </VStack>
  );
}
