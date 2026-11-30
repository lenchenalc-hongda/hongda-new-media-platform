# WOS V1 Inbox and Order Detail Visual QA

Date: 2026-11-30

Scope:

- Workshop Inbox collapsed-card hierarchy.
- Full read-only manufacturing order detail.
- Desktop 1280px and mobile 390px / 360px layouts.

Evidence:

- `inbox-1280.png`
- `inbox-390.png`
- `inbox-360.png`
- `detail-1280.png`
- `detail-390.png`
- `detail-360.png`

Method and limits:

- The fixture uses the current Production order data contract for
  `WOS-20261129-5D4ADC73FBDF`: project `AG铁片`, product `股份款`,
  quantity 3500, V1 / version 2, four current PNG registrations, and no
  material, Baseline, confirmation, or START_RELEASE receipt.
- Browser authentication and API responses were isolated local fixtures.
  No Production request was written and no synthetic Production order was
  created.
- No QA employee session was available. These images are local contract
  visual QA, not employee E2E acceptance.
- The local browser had no Storage signing session, so the image cards show
  their intentional unavailable-preview state. Production API read-only
  verification confirmed four registered private images and canonical
  tenant/order/version/category/image paths.
- `canStart=false` and the absence of a Manager `START_RELEASE` receipt remain
  visible in the detail evidence.
