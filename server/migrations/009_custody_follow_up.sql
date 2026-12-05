BEGIN;

ALTER TABLE webos_assets.event
    DROP CONSTRAINT event_kind_check,
    ADD CONSTRAINT event_kind_check CHECK (kind IN (
        'register','assign','return','repair','repaired','retire','loss','follow-up','recover','replace','transfer'
    )),
    ADD COLUMN follow_up text,
    ADD COLUMN replacement_asset text COLLATE "C",
    ADD CONSTRAINT event_follow_up CHECK (
        (kind<>'follow-up' OR follow_up IS NOT NULL)
        AND (follow_up IS NULL OR (kind IN ('loss','follow-up')
            AND follow_up=webos_assets.trim_field(follow_up) AND length(follow_up) BETWEEN 1 AND 120))
    ),
    ADD CONSTRAINT event_replacement CHECK ((kind='replace')=(replacement_asset IS NOT NULL)
        AND replacement_asset IS DISTINCT FROM asset),
    ADD FOREIGN KEY (snapshot,replacement_asset) REFERENCES webos_assets.equipment(snapshot,id),
    ADD UNIQUE (snapshot,replacement_asset);

CREATE OR REPLACE VIEW webos_assets.recorded_event AS
    SELECT e.snapshot,e.asset,e.pos,e.kind,e.stamp,e.condition,e.note,e.null_site,e.null_origin,e.null_location,
           l.holder,l.due,p.site,t.location,e.follow_up,e.replacement_asset
    FROM webos_assets.event e
    LEFT JOIN webos_assets.loan l USING(snapshot,asset,pos)
    LEFT JOIN webos_assets.placement p USING(snapshot,asset,pos)
    LEFT JOIN webos_assets.transfer t USING(snapshot,asset,pos);

CREATE OR REPLACE FUNCTION webos_assets.load_native(who text,file_id uuid,edition bigint,doc jsonb) RETURNS bigint
LANGUAGE plpgsql SET search_path=pg_catalog AS $$
DECLARE s bigint; previous_snapshot bigint;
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
    INSERT INTO webos_assets.event(snapshot,asset,pos,kind,stamp,condition,note,null_site,null_origin,null_location,follow_up,replacement_asset)
        SELECT s,a->>'id',n,v->>'kind',v->>'at',v->>'condition',v->>'note',
               (v->'site') IS NOT DISTINCT FROM 'null'::jsonb,(v->'from_site') IS NOT DISTINCT FROM 'null'::jsonb,
               (v->'location') IS NOT DISTINCT FROM 'null'::jsonb,v->>'followUp',v->>'replacementId'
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
            WHEN e.kind='recover' THEN prior.kind IN ('loss','follow-up')
            WHEN e.kind IN ('follow-up','replace') THEN prior.kind IN ('loss','follow-up') AND prior.condition=e.condition
        END) IS DISTINCT FROM true
    ) THEN
        RAISE EXCEPTION 'Invalid equipment lifecycle transition' USING ERRCODE='22023';
    END IF;

    IF EXISTS (
        WITH RECURSIVE chain(origin,target) AS (
            SELECT asset,replacement_asset FROM webos_assets.event WHERE snapshot=s AND replacement_asset IS NOT NULL
            UNION
            SELECT c.origin,e.replacement_asset FROM chain c
            JOIN webos_assets.event e ON (e.snapshot,e.asset)=(s,c.target) WHERE e.replacement_asset IS NOT NULL
        )
        SELECT FROM chain WHERE origin=target
    ) THEN RAISE EXCEPTION 'Equipment replacements cannot form a cycle' USING ERRCODE='22023'; END IF;

    SELECT snapshot INTO previous_snapshot FROM webos_assets.snapshot WHERE (subject,item,ordinal)=(who,file_id,edition-1);
    IF EXISTS (
        SELECT FROM webos_assets.recorded_event old
        LEFT JOIN webos_assets.recorded_event revised ON (revised.snapshot,revised.asset,revised.pos)=(s,old.asset,old.pos)
        WHERE old.snapshot=previous_snapshot AND EXISTS(
            SELECT FROM webos_assets.event lost WHERE (lost.snapshot,lost.asset,lost.kind)=(old.snapshot,old.asset,'loss')
        ) AND to_jsonb(old)-'snapshot' IS DISTINCT FROM to_jsonb(revised)-'snapshot'
    ) THEN RAISE EXCEPTION 'Keep the accepted missing-equipment history' USING ERRCODE='WF409'; END IF;
    RETURN s;
END;
$$;

CREATE OR REPLACE FUNCTION webos_assets.export_native(wanted bigint) RETURNS jsonb
LANGUAGE sql STABLE SET search_path=pg_catalog AS $$
    SELECT jsonb_build_object('app','asset-register','version',1,'assets',coalesce((
        SELECT jsonb_agg(jsonb_build_object('id',a.id,'name',a.name,'serial',a.serial,'location',a.location,
                          'history',b.events,'attachments',coalesce(f.files,'[]')) ORDER BY a.pos)
          FROM webos_assets.equipment a
          CROSS JOIN LATERAL (
              SELECT jsonb_agg(jsonb_build_object(
                         'kind',e.kind,'at',e.stamp,'condition',e.condition,'note',e.note,
                         'person',coalesce(loan.holder,returned.holder,''),'due',coalesce(loan.due,''))
                     || CASE WHEN destination.id IS NOT NULL OR e.null_site THEN jsonb_build_object('site',destination.wire) ELSE '{}'::jsonb END
                     || CASE WHEN e.kind='transfer' AND origin.id IS NOT NULL OR e.null_origin THEN jsonb_build_object('from_site',origin.wire) ELSE '{}'::jsonb END
                     || CASE WHEN t.pos IS NOT NULL OR e.null_location THEN jsonb_build_object('location',t.location) ELSE '{}'::jsonb END
                     || jsonb_strip_nulls(jsonb_build_object('followUp',detail.follow_up,'replacementId',detail.replacement_asset))
                     ORDER BY e.pos) AS events
                FROM webos_assets.event_context e
                JOIN webos_assets.event detail USING (snapshot,asset,pos)
                LEFT JOIN webos_assets.loan loan USING (snapshot,asset,pos)
                LEFT JOIN webos_assets.loan returned ON (returned.snapshot,returned.asset,returned.pos)=(e.snapshot,e.asset,e.prior_op) AND e.kind IN ('return','loss')
                LEFT JOIN webos_assets.placement place ON (place.snapshot,place.asset,place.pos)=(e.snapshot,e.asset,e.current_place)
                LEFT JOIN webos_assets.site_wire destination ON (destination.snapshot,destination.id)=(place.snapshot,place.site)
                LEFT JOIN webos_assets.placement previous ON (previous.snapshot,previous.asset,previous.pos)=(e.snapshot,e.asset,e.prior_place) AND e.kind='transfer'
                LEFT JOIN webos_assets.site_wire origin ON (origin.snapshot,origin.id)=(previous.snapshot,previous.site)
                LEFT JOIN webos_assets.transfer t ON (t.snapshot,t.asset,t.pos)=(e.snapshot,e.asset,e.pos)
               WHERE e.snapshot=a.snapshot AND e.asset=a.id
          ) b
          CROSS JOIN LATERAL (
              SELECT jsonb_agg(jsonb_build_object('id',x.id,'name',x.name,'type',x.media_type,
                      'size',octet_length(c.bytes),'data',replace(encode(c.bytes,'base64'),chr(10),'')) ORDER BY x.pos) AS files
                FROM webos_assets.attachment x JOIN webos_files.content c USING (digest)
               WHERE x.snapshot=a.snapshot AND x.asset=a.id
          ) f
         WHERE a.snapshot=wanted),'[]'))
        || CASE WHEN s.has_project THEN jsonb_build_object('projectId',s.project) ELSE '{}'::jsonb END
        || CASE WHEN s.has_sites THEN jsonb_build_object('sites',coalesce((
                SELECT jsonb_agg(wire ORDER BY pos) FROM webos_assets.site_wire WHERE snapshot=wanted),'[]')) ELSE '{}'::jsonb END
      FROM webos_assets.snapshot s WHERE s.snapshot=wanted
$$;

COMMIT;
