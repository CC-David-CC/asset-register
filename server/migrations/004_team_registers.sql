BEGIN;
CREATE VIEW webos_assets.team_edition AS
    SELECT subject AS owner_subject, item, ordinal, project AS document_key FROM webos_assets.snapshot;
REVOKE ALL ON webos_assets.team_edition FROM PUBLIC;
INSERT INTO webos_teams.document_format VALUES('asset-register','.assetregister','webos_assets.team_edition'::regclass);
INSERT INTO webos_teams.command VALUES ('asset-register','asset-register.read-project'),('asset-register','asset-register.edit-project');

-- The editor appends custody events. Join the event-specific facts so adding a
-- site to an earlier unplaced event also changes its recorded history.
CREATE VIEW webos_assets.recorded_event AS
    SELECT e.*, l.holder, l.due, p.site, t.location
    FROM webos_assets.event e
    LEFT JOIN webos_assets.loan l USING(snapshot,asset,pos)
    LEFT JOIN webos_assets.placement p USING(snapshot,asset,pos)
    LEFT JOIN webos_assets.transfer t USING(snapshot,asset,pos);

CREATE FUNCTION webos_assets.custody_facts(edition bigint) RETURNS TABLE(kind text,fact jsonb)
LANGUAGE sql STABLE SET search_path=pg_catalog AS $$
    SELECT 'equipment',jsonb_build_array(id,pos) FROM webos_assets.equipment WHERE snapshot=edition
    UNION ALL SELECT 'event',to_jsonb(e)-'snapshot' FROM webos_assets.recorded_event e WHERE snapshot=edition
    UNION ALL SELECT 'attachment',to_jsonb(a)-'snapshot' FROM webos_assets.attachment a WHERE snapshot=edition
    UNION ALL SELECT 'site',to_jsonb(s)-'snapshot' FROM webos_assets.site s WHERE snapshot=edition
$$;
REVOKE ALL ON webos_assets.recorded_event FROM PUBLIC;
REVOKE ALL ON FUNCTION webos_assets.custody_facts(bigint) FROM PUBLIC;

CREATE OR REPLACE FUNCTION webos_assets.accept_revision() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE edition bigint; prior_snapshot bigint; next_snapshot bigint;
BEGIN
    IF TG_TABLE_NAME='revision' THEN
        IF NOT EXISTS(SELECT FROM webos_files.location WHERE (subject,id)=(NEW.subject,NEW.id) AND lower(name) LIKE '%.assetregister')
           AND NOT EXISTS(SELECT FROM webos_files.preview_item WHERE (subject,id,app)=(NEW.subject,NEW.id,'asset-register'))
           THEN RETURN NEW; END IF;
        IF NEW.actor=NEW.subject THEN
            PERFORM webos_assets.admit(NEW.subject);
        ELSIF webos_teams.submitted_revision('asset-register',NEW.subject,NEW.id,NEW.ordinal,NEW.actor,NEW.digest) IS DISTINCT FROM true THEN
            RAISE EXCEPTION 'An accepted equipment register contribution is required' USING ERRCODE='42501';
        ELSE
            SELECT snapshot INTO STRICT prior_snapshot FROM webos_assets.snapshot
             WHERE (subject,item,ordinal)=(NEW.subject,NEW.id,NEW.ordinal-1);
        END IF;
        edition:=NEW.ordinal;
    ELSE
        IF (lower(NEW.name) NOT LIKE '%.assetregister' AND NOT EXISTS(SELECT FROM webos_files.preview_item
               WHERE (subject,id,app)=(NEW.subject,NEW.id,'asset-register')))
           OR EXISTS(SELECT FROM webos_files.item WHERE (subject,id)=(NEW.subject,NEW.id) AND directory) THEN RETURN NEW; END IF;
        PERFORM webos_assets.admit(NEW.subject);
        SELECT max(ordinal) INTO edition FROM webos_files.revision WHERE (subject,id)=(NEW.subject,NEW.id);
    END IF;
    IF edition IS NULL THEN RETURN NEW; END IF;
    next_snapshot:=webos_assets.import_native(NEW.subject,NEW.id,edition);
    IF prior_snapshot IS NOT NULL AND EXISTS (
        SELECT * FROM webos_assets.custody_facts(prior_snapshot)
        EXCEPT SELECT * FROM webos_assets.custody_facts(next_snapshot)
    ) THEN
        RAISE EXCEPTION 'A contribution must retain the recorded custody history and attachments' USING ERRCODE='42501';
    END IF;
    INSERT INTO webos_files.versioned_item VALUES(NEW.subject,NEW.id) ON CONFLICT DO NOTHING;
    INSERT INTO webos_files.preview_item VALUES(NEW.subject,NEW.id,'asset-register') ON CONFLICT DO NOTHING;
    IF NOT EXISTS(SELECT FROM webos_files.preview_item WHERE (subject,id,app)=(NEW.subject,NEW.id,'asset-register')) THEN
        RAISE EXCEPTION 'File belongs to another application' USING ERRCODE='22023';
    END IF;
    RETURN NEW;
EXCEPTION WHEN data_exception OR integrity_constraint_violation OR no_data_found OR too_many_rows THEN
    RAISE EXCEPTION 'Invalid Asset Register project' USING ERRCODE='22023';
END;
$$;
COMMIT;
