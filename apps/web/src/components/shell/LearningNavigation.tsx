import { useEffect, useState } from "react";
import { createPortal } from "react-dom";
import { MobileNav } from "@astryxdesign/core/MobileNav";
import { NavIcon } from "@astryxdesign/core/NavIcon";
import {
  SideNav,
  SideNavItem,
  SideNavSection,
  type SideNavCollapsibleConfig,
} from "@astryxdesign/core/SideNav";
import { Text } from "@astryxdesign/core/Text";
import { TopNavHeading } from "@astryxdesign/core/TopNav";
import { useTranslator } from "@astryxdesign/core/i18n";
import { Bell, BookOpen, BookOpenCheck, Home, Megaphone } from "lucide-react";
import { getMessages, type Locale } from "../../lib/i18n";
import { CourseMark } from "../../lib/learning/course-icons";
import {
  MOBILE_NAV_REQUEST_EVENT,
  MOBILE_NAV_STATE_EVENT,
  type MobileNavRequestDetail,
  type MobileNavStateDetail,
} from "../../lib/learning/mobile-navigation";
import type { CourseInfo } from "../../lib/learning/types";
import { localizedPath, routes, type AppPath } from "../../lib/routes";
import AstryxIntlProvider from "./AstryxIntlProvider";

interface Props {
  currentPath: AppPath;
  courses: CourseInfo[];
  isAuthenticated: boolean;
  locale: Locale;
}

function LearningNavigationContent({ currentPath, courses, isAuthenticated, locale }: Props) {
  const translateAstryx = useTranslator();
  const messages = getMessages(locale);
  const copy = messages.navigation;
  const courseCopy = messages.course;
  const hasMemberCourses = courses.some((course) => course.participant);
  const [isSidebarCollapsed, setSidebarCollapsed] = useState(false);
  const [isMobileNavOpen, setMobileNavOpen] = useState(false);
  const [isMobile, setIsMobile] = useState(false);
  const activeCourseKey = courses.find((course) => currentPath.startsWith(course.href))?.href;
  const [expandedCourseKey, setExpandedCourseKey] = useState<string | undefined>(activeCourseKey);

  useEffect(() => {
    setExpandedCourseKey(activeCourseKey);
  }, [activeCourseKey]);

  const activeWeekKey = courses
    .flatMap((course) =>
      course.weeks.map((week) => ({
        key: `${course.href}/${week.slug}`,
        href: week.href,
      })),
    )
    .find(({ href }) => currentPath.startsWith(href))?.key;
  const [expandedWeekKey, setExpandedWeekKey] = useState<string | undefined>(activeWeekKey);

  useEffect(() => {
    setExpandedWeekKey(activeWeekKey);
  }, [activeWeekKey]);

  const activeReadingCategoryKey = courses
    .flatMap((course) =>
      course.weeks.map((week) => ({
        key: `${course.href}/${week.slug}/readings`,
        isActive: week.readings.some((reading) => reading.href === currentPath),
      })),
    )
    .find(({ isActive }) => isActive)?.key;
  const [expandedReadingCategoryKey, setExpandedReadingCategoryKey] = useState<string | undefined>(
    activeReadingCategoryKey,
  );

  useEffect(() => {
    setExpandedReadingCategoryKey(activeReadingCategoryKey);
  }, [activeReadingCategoryKey]);

  useEffect(() => {
    const media = window.matchMedia("(max-width: 1024px)");
    const synchronizeViewport = () => {
      setIsMobile(media.matches);
      if (!media.matches) {
        setMobileNavOpen(false);
      }
    };
    const handleRequest = (event: Event) => {
      setMobileNavOpen((event as CustomEvent<MobileNavRequestDetail>).detail.isOpen);
    };

    synchronizeViewport();
    media.addEventListener("change", synchronizeViewport);
    window.addEventListener(MOBILE_NAV_REQUEST_EVENT, handleRequest);
    return () => {
      media.removeEventListener("change", synchronizeViewport);
      window.removeEventListener(MOBILE_NAV_REQUEST_EVENT, handleRequest);
    };
  }, []);

  const setMobileNavigationOpen = (isOpen: boolean) => {
    setMobileNavOpen(isOpen);
    window.dispatchEvent(
      new CustomEvent<MobileNavStateDetail>(MOBILE_NAV_STATE_EVENT, {
        detail: { isOpen },
      }),
    );
  };

  const collapsible: SideNavCollapsibleConfig = {
    buttonLabel: copy.collapse,
    isCollapsed: isSidebarCollapsed,
    onCollapsedChange: setSidebarCollapsed,
  };

  const courseNavigation = (course: CourseInfo) => {
    const hasChildren = course.pages.length > 0 || course.weeks.length > 0;

    return (
      <SideNavItem
        {...(hasChildren
          ? {
              collapsible: {
                isCollapsed: expandedCourseKey !== course.href,
                onCollapsedChange: (isCollapsed) =>
                  setExpandedCourseKey(isCollapsed ? undefined : course.href),
              },
            }
          : {})}
        endContent={
          course.participant ? (
            <Text type="supporting" color="secondary" hasTabularNumbers>
              {course.participant.progress}%
            </Text>
          ) : undefined
        }
        href={localizedPath(locale, course.href)}
        icon={
          <CourseMark
            href={localizedPath(locale, course.href)}
            isCollapsed={isSidebarCollapsed}
            mark={course.navMark}
          />
        }
        isSelected={currentPath === course.href}
        key={course.href}
        label={course.title}
        onClick={() => setExpandedCourseKey(course.href)}
      >
        {hasChildren ? (
          <>
            {course.pages.map((page) => (
              <SideNavItem
                href={localizedPath(locale, page.href)}
                isSelected={currentPath === page.href}
                key={page.page}
                label={page.label}
                size="sm"
              />
            ))}
            {course.weeks.map((week) => {
              const weekKey = `${course.href}/${week.slug}`;
              const readingCategoryKey = `${weekKey}/readings`;
              const hasWeekContent =
                week.tasks.length > 0 || week.readings.length > 0 || week.pages.length > 0;
              const isReadingActive = week.readings.some((reading) => reading.href === currentPath);

              return (
                <SideNavItem
                  {...(hasWeekContent
                    ? {
                        collapsible: {
                          isCollapsed: expandedWeekKey !== weekKey,
                          onCollapsedChange: (isCollapsed) =>
                            setExpandedWeekKey(isCollapsed ? undefined : weekKey),
                        },
                      }
                    : {})}
                  href={localizedPath(locale, week.href)}
                  isSelected={currentPath === week.href}
                  key={week.slug}
                  label={`${courseCopy.week} ${week.number} · ${week.title}`}
                  size="sm"
                >
                  {week.navigation.map((item) => (
                    <SideNavItem
                      href={localizedPath(locale, item.href)}
                      isSelected={currentPath === item.href}
                      key={`${item.kind}/${item.slug}`}
                      label={item.title}
                      size="sm"
                    />
                  ))}
                  {week.readings.length > 0 ? (
                    <SideNavItem
                      collapsible={{
                        isCollapsed: expandedReadingCategoryKey !== readingCategoryKey,
                        onCollapsedChange: (isCollapsed) =>
                          setExpandedReadingCategoryKey(
                            isCollapsed ? undefined : readingCategoryKey,
                          ),
                      }}
                      endContent={
                        <Text type="supporting" color="secondary" hasTabularNumbers>
                          {week.readings.length}
                        </Text>
                      }
                      icon={BookOpen}
                      isSelected={isReadingActive}
                      label={copy.readingMaterials}
                      size="sm"
                    >
                      {week.readings.map((reading) => (
                        <SideNavItem
                          href={localizedPath(locale, reading.href)}
                          isSelected={currentPath === reading.href}
                          key={reading.slug}
                          label={reading.title}
                          size="sm"
                        />
                      ))}
                    </SideNavItem>
                  ) : null}
                </SideNavItem>
              );
            })}
          </>
        ) : null}
      </SideNavItem>
    );
  };

  const navigationSections = (
    <>
      {isAuthenticated ? (
        <SideNavSection title={copy.workspace} isHeaderHidden>
          <SideNavItem
            href={localizedPath(locale, routes.desk.path())}
            icon={Home}
            isSelected={currentPath === routes.desk.path()}
            label={copy.desk}
          />
          <SideNavItem
            href={localizedPath(locale, routes.activity.path())}
            icon={Bell}
            isSelected={currentPath === routes.activity.path()}
            label={copy.activity}
          />
          <SideNavItem
            href={localizedPath(locale, routes.announcements.path())}
            icon={Megaphone}
            isSelected={currentPath === routes.announcements.path()}
            label={copy.announcements}
          />
        </SideNavSection>
      ) : null}

      <SideNavSection
        title={hasMemberCourses ? copy.courses : copy.availableCoursesTitle}
        subtitle={`${courses.length} ${
          hasMemberCourses ? copy.activeCourses : copy.availableCourses
        }`}
      >
        {courses.map((course) => courseNavigation(course))}
      </SideNavSection>
    </>
  );

  return (
    <>
      <SideNav
        className="ainigma-learning-navigation"
        collapsible={collapsible}
        resizable={{
          defaultWidth: 256,
          minWidth: 224,
          maxWidth: 320,
        }}
      >
        {navigationSections}
      </SideNav>

      {isMobile
        ? createPortal(
            <MobileNav
              className="ainigma-learning-navigation"
              data-testid="ainigma-mobile-navigation"
              header={
                <TopNavHeading
                  heading="Ainigma"
                  headingHref={localizedPath(
                    locale,
                    isAuthenticated ? routes.desk.path() : routes.home.path(),
                  )}
                  logo={<NavIcon icon={<BookOpenCheck size={17} aria-hidden="true" />} />}
                  superheading={copy.university}
                />
              }
              id="ainigma-mobile-navigation"
              isOpen={isMobileNavOpen}
              label={translateAstryx("@astryx.mobileNav.navigation")}
              onClick={(event) => {
                if (event.target instanceof Element && event.target.closest("a[href]")) {
                  setMobileNavigationOpen(false);
                }
              }}
              onOpenChange={setMobileNavigationOpen}
              side="end"
            >
              {navigationSections}
            </MobileNav>,
            document.body,
          )
        : null}
    </>
  );
}

export default function LearningNavigation(props: Props) {
  return (
    <AstryxIntlProvider locale={props.locale}>
      <LearningNavigationContent {...props} />
    </AstryxIntlProvider>
  );
}
