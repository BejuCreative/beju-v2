-- 12-07 audit: a plan billed every N months counts amount/N a month (Ben Kump 900/2 mo = 450/mo), same rule as crm.js monthlyOf
create or replace view public.v_perf_client_list as
 WITH ce AS (
         SELECT c_1.id,
            c_1.name,
            lower(x.x) AS email
           FROM clients c_1,
            LATERAL unnest(c_1.emails) x(x)
        ), ret AS (
         SELECT DISTINCT ON ((lower(r.email))) lower(r.email) AS email,
            ce.id AS client_id,
            COALESCE(ce.name, r.name) AS name,
            r.amount,
            r."interval",
            r.current_period_end,
            r.started_at,
            round(r.amount / GREATEST(1::numeric, round(EXTRACT(epoch FROM (r.current_period_end - r.started_at)) / 86400.0 / 30.44 / GREATEST(1, COALESCE(r.invoices_paid, 1))::numeric)), 2) AS month_amount
           FROM (retainers r
             LEFT JOIN ce ON ((ce.email = lower(r.email))))
          WHERE (r.status = ANY (ARRAY['active'::text, 'trialing'::text, 'past_due'::text]))
          ORDER BY (lower(r.email)), r.started_at DESC
        ), pk AS (
         SELECT DISTINCT o.client_id
           FROM orders o
          WHERE ((o.status = 'open'::text) AND (o.kind <> 'monthly'::text))
        ), rec AS (
         SELECT DISTINCT p.client_id
           FROM payments p
          WHERE ((NOT COALESCE(p.refunded, false)) AND (p.paid_at > (now() - '60 days'::interval)) AND (p.client_id IS NOT NULL))
        ), ids AS (
         SELECT ret_1.client_id,
            ret_1.email,
            1 AS pri
           FROM ret ret_1
        UNION ALL
         SELECT pk.client_id,
            NULL::text,
            2
           FROM pk
        UNION ALL
         SELECT rec.client_id,
            NULL::text,
            3
           FROM rec
        ), best AS (
         SELECT DISTINCT ON (COALESCE((ids.client_id)::text, ids.email)) ids.client_id,
            ids.email,
            ids.pri
           FROM ids
          ORDER BY COALESCE((ids.client_id)::text, ids.email), ids.pri
        )
 SELECT COALESCE(b.email, ( SELECT lower(p.email) AS lower
           FROM payments p
          WHERE ((p.client_id = b.client_id) AND (p.email IS NOT NULL))
          ORDER BY p.paid_at DESC
         LIMIT 1), ( SELECT lower(c_1.emails[1]) AS lower
           FROM clients c_1
          WHERE (c_1.id = b.client_id))) AS client_email,
    b.client_id,
    COALESCE(ret.name, c.name) AS client_name,
        CASE b.pri
            WHEN 1 THEN 'monthly'::text
            WHEN 2 THEN 'pack'::text
            ELSE 'recent'::text
        END AS kind,
        CASE
            WHEN (b.pri = 1) THEN
            CASE ret."interval"
                WHEN 'month'::text THEN ret.month_amount
                WHEN 'year'::text THEN round((ret.amount / (12)::numeric), 2)
                ELSE NULL::numeric
            END
            ELSE NULL::numeric
        END AS mrr_usd,
        CASE
            WHEN (b.pri = 1) THEN COALESCE(( SELECT (o.shorts_bought || ' Shorts / mo'::text)
               FROM orders o
              WHERE ((o.client_id = b.client_id) AND (o.kind = 'monthly'::text) AND (o.status = 'open'::text))
              ORDER BY o.opened_at DESC
             LIMIT 1), (CASE WHEN ret."interval" = 'month'::text THEN (('$'::text || (ret.month_amount)::integer) || ' / month'::text) ELSE ((('$'::text || (ret.amount)::integer) || ' / '::text) || ret."interval") END))
            WHEN (b.pri = 2) THEN ( SELECT COALESCE((o.shorts_bought || ' Shorts pack'::text), o.kind) AS "coalesce"
               FROM orders o
              WHERE ((o.client_id = b.client_id) AND (o.status = 'open'::text) AND (o.kind <> 'monthly'::text))
              ORDER BY o.opened_at DESC
             LIMIT 1)
            ELSE ( SELECT COALESCE(p.package, (('$'::text || (p.amount)::integer) || ' order'::text)) AS "coalesce"
               FROM payments p
              WHERE ((p.client_id = b.client_id) AND (NOT COALESCE(p.refunded, false)))
              ORDER BY p.paid_at DESC
             LIMIT 1)
        END AS plan_label,
        CASE
            WHEN (b.pri = 1) THEN ret.current_period_end
            ELSE NULL::timestamp with time zone
        END AS renewal_at
   FROM ((best b
     LEFT JOIN ret ON ((ret.email = b.email)))
     LEFT JOIN clients c ON ((c.id = b.client_id)));
alter view public.v_perf_client_list set (security_invoker = true);
