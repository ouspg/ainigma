---
title: Architecture
description: How Ainigma is divided into deployable parts.
sidebar:
  group:
    label: Architecture
    hideIndex: true
---

Ainigma is currently organized into independently owned areas:

- **Web** contains the participant-facing application.
- **Supabase** contains database-backed services and authentication.
- **Workers** contains runtime contracts and course workers.
- **Infrastructure** contains deployment and operations.

The cross-cutting release workflow is documented in [Course compiler](course-compiler/).
It defines how Git-authored course content becomes a checked, immutable release for the web,
Supabase, and workers.
