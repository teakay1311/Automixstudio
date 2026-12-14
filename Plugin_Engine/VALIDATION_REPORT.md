# Báo cáo kiểm tra cấu trúc — Plugin Spec V6.0

**36/36 kiểm tra tự động đạt.**

- PASS — domain schema valid
- PASS — request schema valid
- PASS — response schema valid
- PASS — event schema valid
- PASS — command IDs disjoint from V5
- PASS — request alternatives match commands
- PASS — result map matches commands
- PASS — all command result references resolvable
- PASS — unique action IDs
- PASS — notification IDs unique and disjoint V5
- PASS — notification actions resolve
- PASS — notification localization placeholders match
- PASS — terminal states have no outgoing transitions
- PASS — all transition targets exist
- PASS — canonical effect IDs match V5
- PASS — canonical parameter IDs match V5
- PASS — scan request accepted
- PASS — scan request missing idempotency rejected
- PASS — negative expectedRevision rejected
- PASS — project parameter request accepted
- PASS — project parameter out of range rejected
- PASS — project CAS envelope required
- PASS — response one-of enforced
- PASS — response result type separate validation
- PASS — job DTO fixture accepted
- PASS — job invalid state rejected
- PASS — job event fixture accepted
- PASS — SQLite V5 -> V6 migration version
- PASS — SQLite integrity check
- PASS — SQLite foreign keys valid
- PASS — default settings DTO valid / consent false
- PASS — plugin/installation fixtures valid
- PASS — SQLite unique active scan guard
- PASS — SQLite blocks nonexistent active profile
- PASS — all commands and notifications documented
- PASS — 56 acceptance cases listed

Chỉ kiểm tra schema, tham chiếu, fixtures và SQLite trên môi trường hiện tại. Chưa chạy 56 ca nghiệm thu sản phẩm, JUCE, pluginval, M1, audio probes hoặc UI. Chưa merge trực tiếp Master Package V5/ UI Kit V4.

## Semantic reference tests

19/19 synthetic fixture tests passed. No real plugin measured.
```text
test_context (__main__.Test.test_context) ... ok
test_disabled_recipe (__main__.Test.test_disabled_recipe) ... ok
test_domain_inverted (__main__.Test.test_domain_inverted) ... ok
test_expected_inverted (__main__.Test.test_expected_inverted) ... ok
test_false_pass (__main__.Test.test_false_pass) ... ok
test_hidden (__main__.Test.test_hidden) ... ok
test_job_success (__main__.Test.test_job_success) ... ok
test_missing_actual (__main__.Test.test_missing_actual) ... ok
test_missing_metric (__main__.Test.test_missing_metric) ... ok
test_nonfinite (__main__.Test.test_nonfinite) ... ok
test_nonmonotone (__main__.Test.test_nonmonotone) ... ok
test_notification (__main__.Test.test_notification) ... ok
test_pin (__main__.Test.test_pin) ... ok
test_positive_profile (__main__.Test.test_positive_profile) ... ok
test_required (__main__.Test.test_required) ... ok
test_table_empty (__main__.Test.test_table_empty) ... ok
test_unverified_vector (__main__.Test.test_unverified_vector) ... ok
test_verified_vector (__main__.Test.test_verified_vector) ... ok
test_worker_schema (__main__.Test.test_worker_schema) ... ok

----------------------------------------------------------------------
Ran 19 tests in 0.068s

OK

```
