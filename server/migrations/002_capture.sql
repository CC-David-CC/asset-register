BEGIN;
CREATE FUNCTION webos_assets.import_native(who text,file_id uuid,edition bigint) RETURNS bigint
LANGUAGE plpgsql SET search_path=pg_catalog AS $$
DECLARE s bigint; doc jsonb; asset_row record; file_row record; payload bytea;
BEGIN
    SELECT k.snapshot INTO s FROM webos_assets.snapshot k WHERE (k.subject,k.item,k.ordinal)=(who,file_id,edition);
    IF FOUND THEN RETURN s; END IF;
    SELECT convert_from(c.bytes,'UTF8')::jsonb INTO STRICT doc FROM webos_files.revision r JOIN webos_files.content c USING(digest)
      WHERE (r.subject,r.id,r.ordinal)=(who,file_id,edition);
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
    FOR asset_row IN SELECT v,v->>'id' AS id,n FROM jsonb_array_elements(doc->'assets') WITH ORDINALITY x(v,n) LOOP
        INSERT INTO webos_assets.equipment VALUES(s,asset_row.id,asset_row.n,asset_row.v->>'name',asset_row.v->>'serial',asset_row.v->>'location');
        IF jsonb_typeof(asset_row.v->'history') IS DISTINCT FROM 'array' OR jsonb_array_length(asset_row.v->'history')=0 THEN
            RAISE EXCEPTION 'Equipment needs a registration event' USING ERRCODE='22023';
        END IF;
        INSERT INTO webos_assets.event
            SELECT s,asset_row.id,n,v->>'kind',v->>'at',v->>'condition',v->>'note',
                   (v->'site') IS NOT DISTINCT FROM 'null'::jsonb,(v->'from_site') IS NOT DISTINCT FROM 'null'::jsonb,
                   (v->'location') IS NOT DISTINCT FROM 'null'::jsonb
              FROM jsonb_array_elements(asset_row.v->'history') WITH ORDINALITY x(v,n);
        INSERT INTO webos_assets.loan
            SELECT s,asset_row.id,n,v->>'person',nullif(v->>'due','') FROM jsonb_array_elements(asset_row.v->'history') WITH ORDINALITY x(v,n)
             WHERE v->>'kind'='assign';
        INSERT INTO webos_assets.placement
            SELECT s,asset_row.id,n,v#>>'{site,id}' FROM jsonb_array_elements(asset_row.v->'history') WITH ORDINALITY x(v,n)
             WHERE v->>'kind' IN ('register','transfer') AND jsonb_typeof(v->'site')='object';
        INSERT INTO webos_assets.transfer
            SELECT s,asset_row.id,n,v->>'location' FROM jsonb_array_elements(asset_row.v->'history') WITH ORDINALITY x(v,n)
             WHERE v->>'kind'='transfer';
        FOR file_row IN SELECT v,n FROM jsonb_array_elements(asset_row.v->'attachments') WITH ORDINALITY x(v,n) LOOP
            payload:=decode(file_row.v->>'data','base64');
            INSERT INTO webos_files.content(bytes) VALUES(payload) ON CONFLICT (digest) DO NOTHING;
            INSERT INTO webos_assets.attachment VALUES(s,asset_row.id,file_row.v->>'id',file_row.n,
                file_row.v->>'name',file_row.v->>'type',encode(sha256(payload),'hex'));
        END LOOP;
    END LOOP;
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
    IF webos_assets.export_native(s) IS DISTINCT FROM doc THEN
        RAISE EXCEPTION 'Unsupported or inconsistent Asset Register facts' USING ERRCODE='22023';
    END IF;
    RETURN s;
END;
$$;
REVOKE ALL ON ALL FUNCTIONS IN SCHEMA webos_assets FROM PUBLIC;
COMMIT;
