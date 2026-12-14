-- Apply once after validated V5 database_v1.sql, coordinator checks schema version=1 and backs up first.
PRAGMA foreign_keys=ON;
BEGIN IMMEDIATE;
CREATE TABLE plugin_catalog(
 plugin_id TEXT PRIMARY KEY, identity_key TEXT NOT NULL UNIQUE, format TEXT NOT NULL CHECK(format IN ('VST3','AUv2','AUv3')),
 native_id TEXT NOT NULL, document TEXT NOT NULL CHECK(json_valid(document)));
CREATE TABLE plugin_installations(
 installation_id TEXT PRIMARY KEY, plugin_id TEXT NOT NULL REFERENCES plugin_catalog(plugin_id), locator_token TEXT NOT NULL,
 fingerprint TEXT CHECK(fingerprint IS NULL OR length(fingerprint)=64), availability TEXT NOT NULL CHECK(availability IN ('present','missing','inaccessible','unsupported')),
 support TEXT NOT NULL CHECK(support IN ('unverified','auto','partial','manual','incompatible')),
 policy TEXT NOT NULL CHECK(policy IN ('auto','prefer','manual_only','disabled')),
 scan_state TEXT NOT NULL CHECK(scan_state IN ('unscanned','queued','scanning','paused','completed','failed','cancelled','stale')),
 quarantined INTEGER NOT NULL CHECK(quarantined IN (0,1)), revision INTEGER NOT NULL CHECK(revision>=0),
 document TEXT NOT NULL CHECK(json_valid(document)), UNIQUE(plugin_id,locator_token));
CREATE TABLE plugin_profiles(
 profile_id TEXT PRIMARY KEY, installation_id TEXT NOT NULL REFERENCES plugin_installations(installation_id), fingerprint TEXT NOT NULL CHECK(length(fingerprint)=64),
 environment_hash TEXT NOT NULL CHECK(length(environment_hash)=64), profile_hash TEXT NOT NULL CHECK(length(profile_hash)=64),
 created_at TEXT NOT NULL, document TEXT NOT NULL CHECK(json_valid(document)), UNIQUE(profile_id,installation_id), UNIQUE(installation_id,profile_hash));
CREATE TABLE plugin_active_profiles(
 installation_id TEXT PRIMARY KEY REFERENCES plugin_installations(installation_id), profile_id TEXT NOT NULL,
 FOREIGN KEY(profile_id,installation_id) REFERENCES plugin_profiles(profile_id,installation_id));
CREATE TABLE plugin_evidence(
 evidence_id TEXT PRIMARY KEY, installation_id TEXT NOT NULL REFERENCES plugin_installations(installation_id),
 fingerprint TEXT NOT NULL CHECK(length(fingerprint)=64), environment_hash TEXT NOT NULL CHECK(length(environment_hash)=64),
 test_id TEXT NOT NULL, outcome TEXT NOT NULL CHECK(outcome IN ('pass','fail','inconclusive','not_run')),
 log_artifact_id TEXT REFERENCES artifacts(id), document TEXT NOT NULL CHECK(json_valid(document)), UNIQUE(evidence_id,installation_id));
CREATE TABLE plugin_profile_evidence(
 profile_id TEXT NOT NULL, evidence_id TEXT NOT NULL, installation_id TEXT NOT NULL,
 PRIMARY KEY(profile_id,evidence_id), FOREIGN KEY(profile_id,installation_id) REFERENCES plugin_profiles(profile_id,installation_id),
 FOREIGN KEY(evidence_id,installation_id) REFERENCES plugin_evidence(evidence_id,installation_id));
CREATE TABLE plugin_scan_batches(batch_id TEXT PRIMARY KEY,scope TEXT NOT NULL CHECK(scope IN ('selected','unscanned','stale','all')),state TEXT NOT NULL CHECK(state IN ('queued','running','paused','cancel_requested','completed','cancelled')),revision INTEGER NOT NULL CHECK(revision>=0),document TEXT NOT NULL CHECK(json_valid(document)));
CREATE TABLE plugin_scan_jobs(
 job_id TEXT PRIMARY KEY, batch_id TEXT REFERENCES plugin_scan_batches(batch_id), installation_id TEXT NOT NULL REFERENCES plugin_installations(installation_id),
 fingerprint TEXT NOT NULL CHECK(length(fingerprint)=64), state TEXT NOT NULL CHECK(state IN ('queued','running','pause_requested','paused','cancel_requested','succeeded','failed','cancelled','skipped')),
 queue_order INTEGER NOT NULL CHECK(queue_order>=0), revision INTEGER NOT NULL CHECK(revision>=0), seq INTEGER NOT NULL CHECK(seq>=0),document TEXT NOT NULL CHECK(json_valid(document)));
CREATE UNIQUE INDEX plugin_one_active_scan ON plugin_scan_jobs(installation_id) WHERE state IN ('queued','running','pause_requested','paused','cancel_requested');
CREATE INDEX plugin_queue_order ON plugin_scan_jobs(state,queue_order);
CREATE INDEX plugin_jobs_batch ON plugin_scan_jobs(batch_id);
CREATE TABLE plugin_scan_events(job_id TEXT NOT NULL REFERENCES plugin_scan_jobs(job_id),seq INTEGER NOT NULL CHECK(seq>=0),document TEXT NOT NULL CHECK(json_valid(document)),PRIMARY KEY(job_id,seq));
CREATE TABLE plugin_observations(id TEXT PRIMARY KEY,installation_id TEXT NOT NULL REFERENCES plugin_installations(installation_id),profile_id TEXT NOT NULL,context_key TEXT NOT NULL CHECK(length(context_key)=64),created_at TEXT NOT NULL,document TEXT NOT NULL CHECK(json_valid(document)),FOREIGN KEY(profile_id,installation_id) REFERENCES plugin_profiles(profile_id,installation_id));
CREATE INDEX plugin_observations_context ON plugin_observations(installation_id,context_key,created_at);
CREATE TABLE plugin_settings(key TEXT PRIMARY KEY CHECK(key='global'),revision INTEGER NOT NULL CHECK(revision>=0),document TEXT NOT NULL CHECK(json_valid(document)));
INSERT INTO plugin_settings VALUES('global',0,'{"enabled":true,"discoveryConsent":false,"customRootTokens":[],"revision":0}');
CREATE TABLE plugin_project_extensions(project_id TEXT PRIMARY KEY REFERENCES projects(id),policy TEXT NOT NULL CHECK(policy IN ('inherit','auto','hybrid','manual')),document TEXT NOT NULL CHECK(json_valid(document)));
CREATE TABLE plugin_effect_pins(effect_id TEXT PRIMARY KEY REFERENCES effects(id),installation_id TEXT NOT NULL REFERENCES plugin_installations(installation_id),profile_id TEXT,state_artifact_id TEXT REFERENCES artifacts(id),document TEXT NOT NULL CHECK(json_valid(document)),FOREIGN KEY(profile_id,installation_id) REFERENCES plugin_profiles(profile_id,installation_id));
CREATE TABLE plugin_snapshot_pins(snapshot_hash TEXT NOT NULL REFERENCES snapshots(hash),effect_id TEXT NOT NULL,installation_id TEXT NOT NULL REFERENCES plugin_installations(installation_id),profile_id TEXT,state_artifact_id TEXT REFERENCES artifacts(id),document TEXT NOT NULL CHECK(json_valid(document)),PRIMARY KEY(snapshot_hash,effect_id),FOREIGN KEY(profile_id,installation_id) REFERENCES plugin_profiles(profile_id,installation_id));
-- Preset/version plugin state blobs are pinned by immutable refs and tracked by the V5 artifact coordinator;
-- use this table to prevent deletion while a preset/version refers to an artifact.
CREATE TABLE plugin_saved_pins(owner_type TEXT NOT NULL CHECK(owner_type IN ('preset','version')),owner_id TEXT NOT NULL,effect_id TEXT NOT NULL,installation_id TEXT NOT NULL REFERENCES plugin_installations(installation_id),profile_id TEXT,state_artifact_id TEXT REFERENCES artifacts(id),document TEXT NOT NULL CHECK(json_valid(document)),PRIMARY KEY(owner_type,owner_id,effect_id),FOREIGN KEY(profile_id,installation_id) REFERENCES plugin_profiles(profile_id,installation_id));
CREATE TRIGGER plugin_profile_evidence_pin_guard BEFORE INSERT ON plugin_profile_evidence BEGIN
 SELECT CASE WHEN NOT EXISTS(SELECT 1 FROM plugin_profiles p JOIN plugin_evidence e ON e.evidence_id=NEW.evidence_id WHERE p.profile_id=NEW.profile_id AND p.installation_id=NEW.installation_id AND e.installation_id=NEW.installation_id AND p.fingerprint=e.fingerprint AND p.environment_hash=e.environment_hash) THEN RAISE(ABORT,'evidence pin mismatch') END;
END;
CREATE TRIGGER plugin_active_fingerprint_guard BEFORE INSERT ON plugin_active_profiles BEGIN
 SELECT CASE WHEN NOT EXISTS(SELECT 1 FROM plugin_profiles p JOIN plugin_installations i ON i.installation_id=NEW.installation_id WHERE p.profile_id=NEW.profile_id AND p.installation_id=i.installation_id AND p.fingerprint=i.fingerprint AND i.availability='present' AND i.quarantined=0) THEN RAISE(ABORT,'active pin mismatch') END;
END;
CREATE TRIGGER plugin_active_fingerprint_update_guard BEFORE UPDATE ON plugin_active_profiles BEGIN
 SELECT CASE WHEN NOT EXISTS(SELECT 1 FROM plugin_profiles p JOIN plugin_installations i ON i.installation_id=NEW.installation_id WHERE p.profile_id=NEW.profile_id AND p.installation_id=i.installation_id AND p.fingerprint=i.fingerprint AND i.availability='present' AND i.quarantined=0) THEN RAISE(ABORT,'active pin mismatch') END;
END;
CREATE TRIGGER plugin_install_invalidate AFTER UPDATE OF fingerprint,availability,quarantined ON plugin_installations WHEN NEW.fingerprint IS NOT OLD.fingerprint OR NEW.availability<>'present' OR NEW.quarantined=1 BEGIN
 DELETE FROM plugin_active_profiles WHERE installation_id=NEW.installation_id;
END;
CREATE TABLE plugin_configuration_evidence(profile_id TEXT NOT NULL REFERENCES plugin_profiles(profile_id), configuration_hash TEXT NOT NULL CHECK(length(configuration_hash)=64), metric_id TEXT NOT NULL, repeat_index INTEGER NOT NULL CHECK(repeat_index>=0), document TEXT NOT NULL CHECK(json_valid(document)), PRIMARY KEY(profile_id,configuration_hash,metric_id,repeat_index));
INSERT INTO schema_migrations VALUES(2,datetime('now'));
COMMIT;
