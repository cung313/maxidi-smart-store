# Product

<!-- impeccable:product-schema 1 -->

## Platform

adaptive

## Users

MAXIDI Smart Store serves system administrators (ADMIN), store managers (MS), and point-of-sale operators (POS). MS and POS accounts are scoped to one retail store; warehouse accounts are not retail users.

## Product Purpose

Unify store sales, shelf inventory, replenishment, store operations, and chain reporting for MAXIDI retail locations.

## Operating Context

Store staff use the system at a retail counter and while managing shelves. Administrators manage stores, accounts, products, prices, and chain-wide reports. POS terminals scan products and accept cash or VietQR; managers review inventory, forecasts, write-offs, and sales.

## Capabilities and Constraints

- Backend: Node.js, TypeScript, Express, `pg`, and Neon PostgreSQL.
- Frontend: Flutter Web and Android, using Riverpod, Dio, and GoRouter.
- Stock changes and receiving operations must remain transactional and lock inventory rows.
- Replenishment lead time defaults to two days; Dispo 19 uses four days.
- Preserve the live AI shelf-audit workflow and `CV_SERVICE_URL`.
- Do not run database migrations against Neon as part of local implementation.
- Store identities include 18 retail stores and the separate `DC-LA` warehouse.
- POS floats are per terminal: 1,500,000 VND for a physical POS and zero for a mobile simulation.

## Brand Commitments

The MAXIDI name and the user-specified light-blue and pink palette are binding: primary `#0284C7`, highlight `#38BDF8`, pale blue `#E0F2FE`, secondary `#DB2777`, light pink `#F472B6`, and pale pink `#FCE7F3`.

## Evidence on Hand

The repository contains runnable backend and Flutter applications, the MAXIDI brand name, product and store seed data, and existing AI shelf-audit routes and screens. No approved product imagery or external brand assets were supplied.

## Product Principles

- Keep store and warehouse identity explicit.
- Make stock, sales, and replenishment information quick to scan.
- Preserve transactional integrity for inventory and payments.
- Make physical POS behavior distinct from simulated-device behavior.
- Do not imply AI automation beyond the existing audited workflow.
