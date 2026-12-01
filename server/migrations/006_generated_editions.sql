BEGIN;

-- The generated writer records custody facts before the Files receipt. The
-- deferred reference requires both to commit together.
ALTER TABLE webos_assets.snapshot ALTER CONSTRAINT snapshot_subject_item_ordinal_fkey
    DEFERRABLE INITIALLY DEFERRED;

-- Share the typed custody and lifecycle validator across both storage paths.

CREATE FUNCTION webos_assets.load_native(who text,file_id uuid,edition bigint,doc jsonb) RETURNS bigint
LANGUAGE plpgsql SET search_path=pg_catalog AS $$
DECLARE s bigint;
BEGIN
    IF (doc->>'app',doc->'version',jsonb_typeof(doc->'assets')) IS DISTINCT FROM ('asset-register'::text,'1'::jsonb,'array'::text) THEN
        RAISE EXCEPTION 'Expected an Asset Register project' USING ERRCODE='22023';
    END IF;
    INSERT INTO webos_assets.snapshot(subject,item,ordinal,project,has_project,has_sites)
        VALUES(who,file_id,edition,doc->>'projectId',doc?'projectId',doc?'sites') RETURNING snapshot INTO s;
    INSERT INTO webos_assets.site(snapshot,id,pos,name,zone)
        SELECT s,v->>'id',n,v->>'name',v->>'zone' FROM jsonb_array_elements(doc->'sites') WITH ORDINALITY x(v,n);
    IF EXISTS (SELECT FROM webos_assets.site t WHERE t.snapshot=s AND NOT EXISTS (
            SELECT FROM pg_timezone_names z WHERE lower(z.name)=lower(btrim(t.zone)) AND left(btrim(t.zone),1) NOT IN ('-','+'))) THEN
        RAISE EXCEPTION 'Unknown site time zone' USING ERRCODE='22023';
    END IF;
    IF EXISTS(SELECT FROM jsonb_array_elements(doc->'assets') a
        WHERE jsonb_typeof(a->'history') IS DISTINCT FROM 'array' OR jsonb_array_length(a->'history')=0) THEN
        RAISE EXCEPTION 'Equipment needs a registration event' USING ERRCODE='22023';
    END IF;
    INSERT INTO webos_assets.equipment
        SELECT s,a->>'id',n,a->>'name',a->>'serial',a->>'location'
        FROM jsonb_array_elements(doc->'assets') WITH ORDINALITY x(a,n);
    INSERT INTO webos_assets.event
        SELECT s,a->>'id',n,v->>'kind',v->>'at',v->>'condition',v->>'note',
               (v->'site') IS NOT DISTINCT FROM 'null'::jsonb,(v->'from_site') IS NOT DISTINCT FROM 'null'::jsonb,
               (v->'location') IS NOT DISTINCT FROM 'null'::jsonb
        FROM jsonb_array_elements(doc->'assets') a
        CROSS JOIN LATERAL jsonb_array_elements(a->'history') WITH ORDINALITY x(v,n);
    INSERT INTO webos_assets.loan
        SELECT s,a->>'id',n,v->>'person',nullif(v->>'due','')
        FROM jsonb_array_elements(doc->'assets') a
        CROSS JOIN LATERAL jsonb_array_elements(a->'history') WITH ORDINALITY x(v,n)
        WHERE v->>'kind'='assign';
    INSERT INTO webos_assets.placement
        SELECT s,a->>'id',n,v#>>'{site,id}'
        FROM jsonb_array_elements(doc->'assets') a
        CROSS JOIN LATERAL jsonb_array_elements(a->'history') WITH ORDINALITY x(v,n)
        WHERE v->>'kind' IN ('register','transfer') AND jsonb_typeof(v->'site')='object';
    INSERT INTO webos_assets.transfer
        SELECT s,a->>'id',n,v->>'location'
        FROM jsonb_array_elements(doc->'assets') a
        CROSS JOIN LATERAL jsonb_array_elements(a->'history') WITH ORDINALITY x(v,n)
        WHERE v->>'kind'='transfer';
    INSERT INTO webos_files.content(bytes)
        SELECT DISTINCT decode(v->>'data','base64')
        FROM jsonb_array_elements(doc->'assets') a
        CROSS JOIN LATERAL jsonb_array_elements(a->'attachments') v
        ON CONFLICT (digest) DO NOTHING;
    INSERT INTO webos_assets.attachment
        SELECT s,a->>'id',v->>'id',n,v->>'name',v->>'type',encode(sha256(decode(v->>'data','base64')),'hex')
        FROM jsonb_array_elements(doc->'assets') a
        CROSS JOIN LATERAL jsonb_array_elements(a->'attachments') WITH ORDINALITY x(v,n);
    IF EXISTS (
        SELECT FROM webos_assets.event_context e
        LEFT JOIN webos_assets.event prior ON (prior.snapshot,prior.asset,prior.pos)=(e.snapshot,e.asset,e.prior_op)
        LEFT JOIN webos_assets.placement old ON (old.snapshot,old.asset,old.pos)=(e.snapshot,e.asset,e.prior_place)
        LEFT JOIN webos_assets.placement dest ON (dest.snapshot,dest.asset,dest.pos)=(e.snapshot,e.asset,e.current_place)
        WHERE e.snapshot=s AND (CASE
            WHEN e.kind='register' THEN e.pos=1
            WHEN e.kind='transfer' THEN prior.kind IN ('register','return','repaired','recover') AND dest.site IS NOT NULL
                                    AND dest.site IS DISTINCT FROM old.site
            WHEN e.kind IN ('assign','repair') THEN prior.kind IN ('register','return','repaired','recover')
            WHEN e.kind='return' THEN prior.kind='assign'
            WHEN e.kind='repaired' THEN prior.kind='repair'
            WHEN e.kind='retire' THEN prior.kind IN ('register','return','repaired','recover','repair')
            WHEN e.kind='loss' THEN prior.kind IN ('register','return','repaired','recover','assign','repair')
            WHEN e.kind='recover' THEN prior.kind='loss'
        END) IS DISTINCT FROM true
    ) THEN
        RAISE EXCEPTION 'Invalid equipment lifecycle transition' USING ERRCODE='22023';
    END IF;
    RETURN s;
END;
$$;

CREATE OR REPLACE FUNCTION webos_assets.import_native(who text,file_id uuid,edition bigint) RETURNS bigint
LANGUAGE plpgsql SET search_path=pg_catalog SET jit=off AS $$
DECLARE s bigint; doc jsonb;
BEGIN
    SELECT snapshot INTO s FROM webos_assets.snapshot WHERE (subject,item,ordinal)=(who,file_id,edition);
    IF FOUND THEN RETURN s; END IF;
    doc:=convert_from(webos_files.revision_bytes(who,file_id,edition),'UTF8')::jsonb;
    s:=webos_assets.load_native(who,file_id,edition,doc);
    IF webos_assets.export_native(s) IS DISTINCT FROM doc THEN
        RAISE EXCEPTION 'Unsupported or inconsistent Asset Register facts' USING ERRCODE='22023';
    END IF;
    RETURN s;
END;
$$;

-- The shared codec contract compares the full reconstruction to the
-- submitted JSON. Rebuild the entire register only once for that check.
CREATE FUNCTION webos_assets.write_edition(who text,file_id uuid,edition bigint,doc jsonb) RETURNS void
LANGUAGE plpgsql SET search_path=pg_catalog SET jit=off AS $$
BEGIN
    PERFORM webos_assets.load_native(who,file_id,edition,doc);
EXCEPTION WHEN data_exception OR integrity_constraint_violation OR no_data_found OR too_many_rows THEN
    RAISE EXCEPTION 'Invalid Asset Register project' USING ERRCODE='22023';
END;
$$;

CREATE FUNCTION webos_assets.read_edition(who text,file_id uuid,edition bigint) RETURNS jsonb
LANGUAGE sql STABLE SET search_path=pg_catalog SET jit=off AS $$
    SELECT webos_assets.export_native(snapshot) FROM webos_assets.snapshot
    WHERE (subject,item,ordinal)=(who,file_id,edition)
$$;

CREATE OR REPLACE FUNCTION webos_assets.accept_revision() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE edition bigint; prior_snapshot bigint; next_snapshot bigint;
BEGIN
    IF TG_TABLE_NAME='revision' THEN
        IF NEW.codec IS DISTINCT FROM 'asset-register/1-json-1'
           AND NOT EXISTS(SELECT FROM webos_files.location WHERE (subject,id)=(NEW.subject,NEW.id) AND lower(name) LIKE '%.assetregister')
           AND NOT EXISTS(SELECT FROM webos_files.preview_item WHERE (subject,id,app)=(NEW.subject,NEW.id,'asset-register'))
           THEN RETURN NEW; END IF;
        IF NEW.actor=NEW.subject THEN
            PERFORM webos_assets.admit(NEW.subject);
        -- The generated team writer already verified the signed proposal.
        -- A proposal saved before conversion may have used a different wire format.
        ELSIF NEW.actor IS DISTINCT FROM webos_files.active_subject()
            OR (NEW.codec IS DISTINCT FROM 'asset-register/1-json-1' AND
                webos_teams.submitted_revision('asset-register',NEW.subject,NEW.id,NEW.ordinal,NEW.actor,NEW.digest) IS DISTINCT FROM true) THEN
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
    IF EXISTS(SELECT FROM webos_files.revision r WHERE (r.subject,r.id,r.ordinal)=(NEW.subject,NEW.id,edition)
        AND r.codec IS NOT NULL AND r.codec<>'asset-register/1-json-1') THEN
        RAISE EXCEPTION 'File belongs to another application' USING ERRCODE='22023';
    END IF;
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

INSERT INTO webos_files.project_codec(codec,app,function_schema,writer,reader)
    VALUES('asset-register/1-json-1','asset-register','webos_assets','write_edition','read_edition');
INSERT INTO webos_files.project_extension VALUES('.assetregister','asset-register/1-json-1');
REVOKE ALL ON FUNCTION webos_assets.load_native(text,uuid,bigint,jsonb),
    webos_assets.write_edition(text,uuid,bigint,jsonb),webos_assets.read_edition(text,uuid,bigint) FROM PUBLIC;
COMMIT;
