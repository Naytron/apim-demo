# Synthetic demo data

All files in this folder are synthetic. Every product, person, supplier, product line,
document, and identifier is fictional and was generated for an Azure API Management
demonstration. No real catalog records, no real supplier terms, no real pricing, and no
real personal data are included. This is a general purpose public demonstration package
and is not tied to any customer or industry.

Content is intentionally limited to routine catalog, documentation, quality, and supplier
administration scenarios. No graphic, violent, or sensitive personal content is present.

## Files

| File | Purpose |
|---|---|
| `products.json` | Eight fictional products plus the shared role and classification model. |
| `documents.json` | Sixteen fictional product documents linked to those products. |
| `search-index.json` | Azure AI Search index definition used by `scripts\Seed-Search.ps1`. |

`products.json` is the single source of truth for the role model. The fallback server, the
seed script, and the tests all read the model from `metadata.roleModel` so that the demo
cannot drift between components.

## Role and classification model

| Classification | Access level | Meaning in the demo |
|---|---:|---|
| Public | 1 | Publishable synthetic catalog information. |
| Internal | 2 | Internal synthetic working material. |
| Restricted | 3 | Restricted synthetic material for assigned catalog staff personas. |
| Confidential | 4 | Confidential synthetic material for the product administrator persona only. |

| Role | Max access level | Partner shared products only | Demo persona |
|---|---:|---|---|
| `ProductAdmin` | 4 | No | Catalog administrator with the broadest synthetic access. |
| `ProductEditor` | 3 | No | Catalog editor without confidential material access. |
| `Partner.Read` | 2 | Yes | External reseller partner, limited to partner shared products. |
| `ReadOnly` | 1 | No | Public catalog or auditor persona. |

Access is granted when both conditions are true:

1. The caller role access level is greater than or equal to the record access level.
2. The record `allowedRoles` array contains the caller role.

For `Partner.Read` a third condition applies: the parent product must have
`partnerShared` set to `true`.

## Deterministic role filtering scenarios

These counts are stable and are asserted by `tests\Validate-Package.ps1`.

| Role | Visible products | Visible documents |
|---|---:|---:|
| `ProductAdmin` | 8 | 16 |
| `ProductEditor` | 7 | 15 |
| `Partner.Read` | 3 | 5 |
| `ReadOnly` | 2 | 3 |

Useful demonstration moments:

| Scenario | Request | Expected result |
|---|---|---|
| Same product, different depth | `GET /products/PROD-DEMO-0001/documents` as `ReadOnly` then as `ProductEditor` | 1 document versus 2 documents. |
| Partner scope boundary | `GET /products/PROD-DEMO-0003` as `Partner.Read` | 403, the product is not partner shared. |
| Classification boundary | `GET /products/PROD-DEMO-0004` as `Partner.Read` | 403, the product is Restricted. |
| Confidential handling | `GET /products/PROD-DEMO-0006` as `ProductEditor` | 403, confidential material is product administrator only. |
| Filtered search | `POST /search` with `"query": "supplier"` as `Partner.Read` | Restricted supplier agreement `DOC-DEMO-0005` is absent. |
| Grounded answer | `POST /research` as `ProductEditor` | Citations only from documents the role can read. |
| AI entitlement boundary | `POST /research` as `Partner.Read` | 403 `insufficient_role` with reason `product_entitlement_denied`. |

## Identifier formats

| Identifier | Pattern | Example |
|---|---|---|
| Product | `^PROD-DEMO-\d{4}$` | `PROD-DEMO-0004` |
| Document | `^DOC-DEMO-\d{4}$` | `DOC-DEMO-0008` |

`PROD-DEMO-9999` and `DOC-DEMO-9999` are reserved as well formed identifiers that do not
exist, so the demo can show a clean 404 without showing a malformed request.

## Document themes

The sixteen synthetic documents cover product specifications, release notes, supplier
agreements, quality reports, partner briefs, and pricing or roadmap material, plus
supporting datasheets, test reports, support bulletins, packaging guides, change logs, and
compliance summaries. All content is safe, clearly synthetic, and non sensitive.

## Seeding notes

`scripts\Seed-Search.ps1` performs the following transformations before upload:

1. Joins `productName`, `lifecycleStatus`, and `partnerShared` from `products.json`.
2. Normalizes date only values such as `2026-01-09` to `2026-01-09T00:00:00Z`, which the
   `Edm.DateTimeOffset` fields require.
3. Uploads with `mergeOrUpload` so repeated runs are idempotent.

Seeding uses a Microsoft Entra token and the Search Index Data Contributor role. Admin
keys are never requested, read, or written by any script in this package.

## Search index shape

`search-index.json` defines the `demo-product-documents` index. The scoring profile is
`demo-product-relevance` and the semantic configuration is `demo-product-semantic`. The
role and filter fields, `classification`, `accessLevel`, `allowedRoles`, `partnerShared`,
and `productId`, are all filterable so that the gateway can build the role derived filter
expression without a caller supplied filter.
