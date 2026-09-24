import { buildCourseRouteKey } from "../../lib/learning/identifiers";
import { useEffect, useMemo, useState } from "react";
import { Badge } from "@astryxdesign/core/Badge";
import { Button } from "@astryxdesign/core/Button";
import { Divider } from "@astryxdesign/core/Divider";
import { EmptyState } from "@astryxdesign/core/EmptyState";
import { IconButton } from "@astryxdesign/core/IconButton";
import { List, ListItem } from "@astryxdesign/core/List";
import { Popover } from "@astryxdesign/core/Popover";
import { HStack, StackItem, VStack } from "@astryxdesign/core/Stack";
import { Heading, Text } from "@astryxdesign/core/Text";
import { RealtimeClient, type RealtimeChannel } from "@supabase/realtime-js";
import {
  Bell,
  BookOpenCheck,
  CheckCircle2,
  ChevronRight,
  Download,
  GitFork,
  Server,
} from "lucide-react";
import { getMessages, type Locale } from "../../lib/i18n";
import {
  buildLearnerActivity,
  formatActivityDescription,
  formatActivityTimestamp,
} from "../../lib/learning/activity";
import {
  clearActivityFeed,
  loadActivityFeed,
  loadActivityRealtimeSession,
} from "../../lib/learning/activity-client";
import type { CourseInfo, LearnerActivity } from "../../lib/learning/types";
import { localizedPath, routes } from "../../lib/routes";
import AstryxIntlProvider from "../shell/AstryxIntlProvider";

interface Props {
  activities: LearnerActivity[];
  courses: CourseInfo[];
  locale: Locale;
}

const activityIcons = {
  artifact: Download,
  instance: Server,
  repository: GitFork,
  "course-access": BookOpenCheck,
  completed: CheckCircle2,
} as const;

function ActivityCenterContent({ activities, courses, locale }: Props) {
  const copy = getMessages(locale).activity;
  const [currentActivities, setCurrentActivities] = useState(activities);
  const [activityError, setActivityError] = useState<string | null>(null);
  const courseByRouteKey = useMemo(
    () =>
      new Map(
        courses.map((course) => [
          buildCourseRouteKey(course.courseDefinitionKey, course.offeringKey),
          course,
        ]),
      ),
    [courses],
  );

  useEffect(() => {
    setCurrentActivities(activities);
  }, [activities]);

  useEffect(() => {
    let cancelled = false;
    let realtime: RealtimeClient | null = null;
    let channel: RealtimeChannel | null = null;
    let refreshRunning = false;
    let refreshQueued = false;

    const refreshActivity = async () => {
      if (refreshRunning) {
        refreshQueued = true;
        return;
      }

      refreshRunning = true;
      try {
        do {
          refreshQueued = false;
          try {
            const snapshots = await loadActivityFeed();
            if (!cancelled) {
              setCurrentActivities(buildLearnerActivity(snapshots, courses));
              setActivityError(null);
            }
          } catch (error) {
            if (!cancelled) {
              console.error("[ainigma activity] refresh failed", error);
              setActivityError(copy.syncError);
            }
            break;
          }
        } while (refreshQueued && !cancelled);
      } finally {
        refreshRunning = false;
      }
    };

    const subscribe = async () => {
      let session = await loadActivityRealtimeSession();
      if (cancelled) return;

      const initialTopic = session.topic;
      realtime = new RealtimeClient(session.realtimeUrl, {
        params: { apikey: session.publishableKey },
        timeout: 10_000,
        accessToken: async () => {
          if (session.expiresAt * 1000 <= Date.now() + 60_000) {
            const refreshed = await loadActivityRealtimeSession();
            if (refreshed.topic !== initialTopic) return null;
            session = refreshed;
          }
          return session.accessToken;
        },
      });
      await realtime.setAuth(session.accessToken);
      if (cancelled) {
        await realtime.disconnect();
        return;
      }

      channel = realtime
        .channel(initialTopic, { config: { private: true } })
        .on("broadcast", { event: "activity_changed" }, () => {
          // Broadcast is only a wake-up signal. The authenticated RPC remains
          // authoritative, so no payload data is trusted or rendered.
          void refreshActivity();
        })
        .subscribe((status) => {
          if (cancelled) return;
          if (status === "SUBSCRIBED") {
            // Close the gap between server rendering and channel subscription.
            void refreshActivity();
          } else if (status === "CHANNEL_ERROR" || status === "TIMED_OUT") {
            setActivityError(copy.syncError);
          }
        });
    };

    void subscribe().catch((error: unknown) => {
      if (!cancelled) {
        console.error("[ainigma activity] subscription failed", error);
        setActivityError(copy.syncError);
      }
    });

    return () => {
      cancelled = true;
      const activeRealtime = realtime;
      const activeChannel = channel;
      if (activeRealtime) {
        void (async () => {
          if (activeChannel) await activeRealtime.removeChannel(activeChannel);
          await activeRealtime.disconnect();
        })().catch((error: unknown) => {
          // Teardown is best-effort after unmount, but must not leave an
          // unhandled rejection if the socket has already failed.
          console.debug("[ainigma activity] subscription cleanup failed", error);
        });
      }
    };
  }, [copy.syncError, courses]);

  const recentActivities = currentActivities.filter((activity) => !activity.isCleared);
  const unreadCount = recentActivities.length;
  const triggerLabel =
    unreadCount > 0 ? copy.triggerUnread.replace("{count}", String(unreadCount)) : copy.trigger;

  const clearRecent = async () => {
    const throughEventId = recentActivities.reduce(
      (latest, activity) => Math.max(latest, activity.eventId),
      0,
    );
    if (throughEventId === 0) return;

    setActivityError(null);
    try {
      const clearedThroughEventId = await clearActivityFeed(throughEventId);
      setCurrentActivities((current) =>
        current.map((activity) =>
          activity.eventId <= clearedThroughEventId ? { ...activity, isCleared: true } : activity,
        ),
      );
    } catch (error) {
      console.error("[ainigma activity] clear failed", error);
      setActivityError(copy.clearError);
    }
  };

  return (
    <Popover
      alignment="end"
      className="activity-popover-layer"
      closeButtonLabel={copy.close}
      label={copy.recent}
      placement="below"
      style={{}}
      width="min(24rem, calc(100vw - var(--spacing-4)))"
      content={
        <VStack className="activity-popover" gap={3} hAlign="stretch">
          <HStack gap={3} vAlign="start">
            <VStack gap={0.5}>
              <Heading level={3}>{copy.recent}</Heading>
              <Text type="supporting" color="secondary">
                {copy.recentDescription}
              </Text>
            </VStack>
            <StackItem size="fill" />
            <Button
              isDisabled={recentActivities.length === 0}
              label={copy.clear}
              clickAction={clearRecent}
              size="sm"
              variant="ghost"
            />
          </HStack>

          {activityError ? (
            <Text role="alert" type="supporting" color="secondary">
              {activityError}
            </Text>
          ) : null}

          <Divider />

          {recentActivities.length > 0 ? (
            <List
              className="activity-recent-list"
              density="compact"
              hasDividers
              header={<Text className="visually-hidden">{copy.eventList}</Text>}
            >
              {recentActivities.map((activity) => {
                const ActivityIcon = activityIcons[activity.kind];
                const course = courseByRouteKey.get(
                  buildCourseRouteKey(activity.courseDefinitionKey, activity.offeringKey),
                );
                return (
                  <ListItem
                    description={
                      <VStack gap={0.5}>
                        <Text type="supporting" color="secondary" maxLines={2}>
                          {formatActivityDescription(activity, copy.description)}
                        </Text>
                        <Text type="supporting" color="secondary">
                          {course?.code ?? activity.offeringKey} ·{" "}
                          {formatActivityTimestamp(activity.occurredAt, locale)}
                        </Text>
                      </VStack>
                    }
                    endContent={<ChevronRight size={16} aria-hidden="true" />}
                    href={localizedPath(locale, activity.href)}
                    key={activity.id}
                    label={
                      <Text type="body" weight="medium" maxLines={2}>
                        {copy.kind[activity.kind]}
                      </Text>
                    }
                    startContent={
                      <span className={`activity-kind-icon kind-${activity.kind}`}>
                        <ActivityIcon size={16} aria-hidden="true" />
                      </span>
                    }
                  />
                );
              })}
            </List>
          ) : (
            <EmptyState
              actions={
                <Button
                  href={localizedPath(locale, routes.activity.path())}
                  label={copy.historyLink}
                  size="sm"
                  variant="secondary"
                />
              }
              description={copy.emptyDescription}
              headingLevel={3}
              icon={<Bell size={20} />}
              isCompact
              title={copy.emptyTitle}
            />
          )}

          {recentActivities.length > 0 ? (
            <>
              <Divider />
              <Button
                href={localizedPath(locale, routes.activity.path())}
                label={copy.historyLink}
                size="sm"
                variant="secondary"
                width="100%"
              />
            </>
          ) : null}
        </VStack>
      }
    >
      <span className="activity-trigger-wrap">
        <IconButton
          icon={<Bell size={17} aria-hidden="true" />}
          label={triggerLabel}
          size="sm"
          tooltip={copy.trigger}
          variant="ghost"
        />
        {unreadCount > 0 ? (
          <span className="activity-count" aria-hidden="true">
            <Badge label={unreadCount} />
          </span>
        ) : null}
      </span>
    </Popover>
  );
}

export default function ActivityCenter(props: Props) {
  return (
    <AstryxIntlProvider locale={props.locale}>
      <ActivityCenterContent {...props} />
    </AstryxIntlProvider>
  );
}
