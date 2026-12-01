BEGIN;
CREATE SCHEMA webos_assets;
CREATE TABLE webos_assets.snapshot (
    snapshot bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    subject text NOT NULL, item uuid NOT NULL, ordinal bigint NOT NULL,
    project text CHECK (project<>''), has_project boolean NOT NULL, has_sites boolean NOT NULL,
    UNIQUE (subject,item,ordinal), FOREIGN KEY (subject,item,ordinal) REFERENCES webos_files.revision,
    CHECK (has_project OR project IS NULL)
);
CREATE TABLE webos_assets.site (
    snapshot bigint REFERENCES webos_assets.snapshot, id text COLLATE "C" CHECK (id ~ '^[A-Za-z0-9-]{1,64}$'),
    pos integer NOT NULL CHECK (pos BETWEEN 1 AND 200),
    name text NOT NULL CHECK (length(name) BETWEEN 1 AND 100 AND name !~ '^[[:space:]]|[[:space:]]$'),
    zone text NOT NULL CHECK (length(zone) BETWEEN 1 AND 80),
    PRIMARY KEY (snapshot,id), UNIQUE (snapshot,pos)
);
CREATE UNIQUE INDEX site_name ON webos_assets.site(snapshot, lower(name));
-- Rust str::trim uses the Unicode White_Space property for equipment fields.
CREATE FUNCTION webos_assets.trim_field(value text) RETURNS text
LANGUAGE sql IMMUTABLE STRICT SET search_path=pg_catalog AS $$
    SELECT btrim(value, U&'\0009\000A\000B\000C\000D\0020\0085\00A0\1680\2000\2001\2002\2003\2004\2005\2006\2007\2008\2009\200A\2028\2029\202F\205F\3000')
$$;
CREATE TABLE webos_assets.equipment (
    snapshot bigint REFERENCES webos_assets.snapshot, id text COLLATE "C" CHECK (webos_assets.trim_field(id)<>''),
    pos integer NOT NULL CHECK (pos>0), name text NOT NULL CHECK (webos_assets.trim_field(name)<>''),
    serial text NOT NULL, location text NOT NULL,
    PRIMARY KEY (snapshot,id), UNIQUE (snapshot,pos)
);
CREATE UNIQUE INDEX equipment_serial ON webos_assets.equipment(snapshot,lower(webos_assets.trim_field(serial))) WHERE webos_assets.trim_field(serial)<>'';

-- Keep the original timestamp spelling and offset. Chrono accepts RFC 3339
-- leap seconds and year zero. Year 2000 has the same leap rule as year zero.
CREATE FUNCTION webos_assets.calendar_day(v text) RETURNS boolean
LANGUAGE sql IMMUTABLE STRICT SET search_path=pg_catalog AS $$
    SELECT v ~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$'
       AND pg_input_is_valid(CASE WHEN left(v,4)='0000' THEN '2000'||substr(v,5) ELSE v END,'date')
$$;
CREATE TABLE webos_assets.event (
    snapshot bigint, asset text COLLATE "C", pos integer CHECK (pos>0),
    kind text NOT NULL CHECK (kind IN ('register','assign','return','repair','repaired','retire','loss','recover','transfer')),
    stamp text NOT NULL CHECK (stamp ~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}[Tt ]([01][0-9]|2[0-3]):[0-5][0-9]:([0-5][0-9]|60)([.][0-9]+)?([Zz]|[+-]([01][0-9]|2[0-3]):[0-5][0-9])$'
        AND webos_assets.calendar_day(left(stamp,10))),
    condition text NOT NULL CHECK (condition IN ('Good','Fair','Damaged')),
    note text NOT NULL CHECK (kind IN ('register','assign','return') OR webos_assets.trim_field(note)<>''),
    null_site boolean NOT NULL, null_origin boolean NOT NULL, null_location boolean NOT NULL,
    PRIMARY KEY (snapshot,asset,pos), FOREIGN KEY (snapshot,asset) REFERENCES webos_assets.equipment
);
CREATE TABLE webos_assets.loan (
    snapshot bigint, asset text COLLATE "C", pos integer,
    holder text NOT NULL CHECK (holder<>'' AND holder=webos_assets.trim_field(holder)),
    due text CHECK (webos_assets.calendar_day(due)),
    PRIMARY KEY (snapshot,asset,pos), FOREIGN KEY (snapshot,asset,pos) REFERENCES webos_assets.event
);
CREATE TABLE webos_assets.placement (
    snapshot bigint, asset text COLLATE "C", pos integer, site text COLLATE "C" NOT NULL,
    PRIMARY KEY (snapshot,asset,pos), FOREIGN KEY (snapshot,asset,pos) REFERENCES webos_assets.event,
    FOREIGN KEY (snapshot,site) REFERENCES webos_assets.site
);
CREATE TABLE webos_assets.transfer (
    snapshot bigint, asset text COLLATE "C", pos integer,
    location text NOT NULL CHECK (location=webos_assets.trim_field(location)),
    PRIMARY KEY (snapshot,asset,pos), FOREIGN KEY (snapshot,asset,pos) REFERENCES webos_assets.event
);
CREATE TABLE webos_assets.attachment (
    snapshot bigint, asset text COLLATE "C", id text COLLATE "C" CHECK (webos_assets.trim_field(id)<>''),
    pos integer NOT NULL CHECK (pos>0), name text NOT NULL CHECK (webos_assets.trim_field(name)<>''),
    media_type text NOT NULL, digest text NOT NULL REFERENCES webos_files.content,
    PRIMARY KEY (snapshot,asset,id), UNIQUE (snapshot,asset,pos), FOREIGN KEY (snapshot,asset) REFERENCES webos_assets.equipment
);

CREATE VIEW webos_assets.event_context AS
    SELECT e.*,
           max(pos) FILTER (WHERE kind<>'transfer') OVER prior AS prior_op,
           max(pos) FILTER (WHERE kind IN ('register','transfer')) OVER prior AS prior_place,
           max(pos) FILTER (WHERE kind IN ('register','transfer')) OVER current_row AS current_place
      FROM webos_assets.event e
      WINDOW prior AS (PARTITION BY snapshot,asset ORDER BY pos ROWS BETWEEN UNBOUNDED PRECEDING AND 1 PRECEDING),
             current_row AS (PARTITION BY snapshot,asset ORDER BY pos ROWS UNBOUNDED PRECEDING);

CREATE VIEW webos_assets.site_wire AS
    SELECT s.*, jsonb_build_object('id',id,'name',name,'zone',zone) AS wire FROM webos_assets.site s;
CREATE FUNCTION webos_assets.export_native(wanted bigint) RETURNS jsonb
LANGUAGE sql STABLE SET search_path=pg_catalog AS $$
    WITH bodies AS (
        SELECT e.asset,jsonb_agg(jsonb_build_object(
                   'kind',e.kind,'at',e.stamp,'condition',e.condition,'note',e.note,
                   'person',coalesce(loan.holder,returned.holder,''),'due',coalesce(loan.due,''))
               || CASE WHEN destination.id IS NOT NULL OR e.null_site THEN jsonb_build_object('site',destination.wire) ELSE '{}'::jsonb END
               || CASE WHEN e.kind='transfer' AND origin.id IS NOT NULL OR e.null_origin THEN jsonb_build_object('from_site',origin.wire) ELSE '{}'::jsonb END
               || CASE WHEN t.pos IS NOT NULL OR e.null_location THEN jsonb_build_object('location',t.location) ELSE '{}'::jsonb END
               ORDER BY e.pos) AS events
          FROM webos_assets.event_context e
          LEFT JOIN webos_assets.loan loan USING (snapshot,asset,pos)
          LEFT JOIN webos_assets.loan returned ON (returned.snapshot,returned.asset,returned.pos)=(e.snapshot,e.asset,e.prior_op) AND e.kind IN ('return','loss')
          LEFT JOIN webos_assets.placement place ON (place.snapshot,place.asset,place.pos)=(e.snapshot,e.asset,e.current_place)
          LEFT JOIN webos_assets.site_wire destination ON (destination.snapshot,destination.id)=(place.snapshot,place.site)
          LEFT JOIN webos_assets.placement previous ON (previous.snapshot,previous.asset,previous.pos)=(e.snapshot,e.asset,e.prior_place) AND e.kind='transfer'
          LEFT JOIN webos_assets.site_wire origin ON (origin.snapshot,origin.id)=(previous.snapshot,previous.site)
          LEFT JOIN webos_assets.transfer t ON (t.snapshot,t.asset,t.pos)=(e.snapshot,e.asset,e.pos)
         WHERE e.snapshot=wanted GROUP BY e.asset
    ), attachments AS (
        SELECT a.asset,jsonb_agg(jsonb_build_object('id',a.id,'name',a.name,'type',a.media_type,
                'size',octet_length(c.bytes),'data',replace(encode(c.bytes,'base64'),chr(10),'')) ORDER BY a.pos) AS files
          FROM webos_assets.attachment a JOIN webos_files.content c USING (digest)
         WHERE a.snapshot=wanted GROUP BY a.asset
    )
    SELECT jsonb_build_object('app','asset-register','version',1,'assets',coalesce((
        SELECT jsonb_agg(jsonb_build_object('id',a.id,'name',a.name,'serial',a.serial,'location',a.location,
                          'history',b.events,'attachments',coalesce(f.files,'[]')) ORDER BY a.pos)
          FROM webos_assets.equipment a LEFT JOIN bodies b ON b.asset=a.id LEFT JOIN attachments f ON f.asset=a.id
         WHERE a.snapshot=wanted),'[]'))
        || CASE WHEN s.has_project THEN jsonb_build_object('projectId',s.project) ELSE '{}'::jsonb END
        || CASE WHEN s.has_sites THEN jsonb_build_object('sites',coalesce((
                SELECT jsonb_agg(wire ORDER BY pos) FROM webos_assets.site_wire WHERE snapshot=wanted),'[]')) ELSE '{}'::jsonb END
      FROM webos_assets.snapshot s WHERE s.snapshot=wanted
$$;
DO $$
DECLARE rel regclass;
BEGIN
    FOR rel IN SELECT oid::regclass FROM pg_class WHERE relnamespace='webos_assets'::regnamespace AND relkind='r' LOOP
        EXECUTE format('ALTER TABLE %s ENABLE ROW LEVEL SECURITY',rel);
    END LOOP;
END;
$$;
REVOKE ALL ON ALL FUNCTIONS IN SCHEMA webos_assets FROM PUBLIC;
COMMIT;
