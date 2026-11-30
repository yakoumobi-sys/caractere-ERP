-- Système de relance et de fidélisation
-- 1. Historique d'achat par client (y compris l'historique importé des exports Yalidine / bordereaux WhatsApp)
-- 2. Segmentation automatique : VIP, actif, à relancer, en sommeil, perdu, prospect
-- 3. Relances quotidiennes priorisées et plafonnées (pas de spam), messages WhatsApp prêts à envoyer
-- 4. Résultats en un clic (intéressé, a commandé, plus tard, injoignable, ne plus contacter)

alter table erp.clients add column if not exists hist_orders integer not null default 0;
alter table erp.clients add column if not exists hist_amount numeric(14,2) not null default 0;
alter table erp.clients add column if not exists hist_last date;

-- Reprise de l'historique écrit dans les notes lors de l'import (une seule fois : seulement si rien n'est encore renseigné)
with p as (
  select id,
    (regexp_match(notes, 'Yalidine : (\d+) colis'))[1]::int yc,
    (regexp_match(notes, 'Yalidine : \d+ colis livré\(s\), (\d+) DA'))[1]::numeric ya,
    to_date((regexp_match(notes, 'dernière livraison (\d\d/\d\d/\d{4})'))[1], 'DD/MM/YYYY') yd,
    (regexp_match(notes, 'Bordereaux WhatsApp : (\d+) commande'))[1]::int bc,
    (regexp_match(notes, 'Bordereaux WhatsApp : \d+ commande\(s\), \d+ pièce\(s\), (\d+) DA'))[1]::numeric ba,
    to_date((regexp_match(notes, 'Bordereaux WhatsApp : [^\n]*dernière le (\d\d/\d\d)'))[1] || '/2026', 'DD/MM/YYYY') bd,
    (regexp_match(notes, 'Message WhatsApp : [^\n]*T\s*=?\s*(\d{3,6})'))[1]::numeric ma
  from erp.clients where notes is not null and hist_orders = 0 and hist_last is null
)
update erp.clients c set
  hist_orders = greatest(coalesce(p.yc, 0), coalesce(p.bc, 0), case when p.ma is not null then 1 else 0 end),
  hist_amount = greatest(coalesce(p.ya, 0), coalesce(p.ba, 0), coalesce(p.ma, 0)),
  hist_last = greatest(p.yd, p.bd)
from p where p.id = c.id;

insert into erp.settings(key, value) values
  ('vip_min_amount', '50000'), ('vip_min_orders', '5'),
  ('relance_after_days', '45'), ('sommeil_after_days', '120'), ('perdu_after_days', '270'),
  ('relances_max_jour', '20'), ('contact_pause_days', '30')
on conflict (key) do nothing;

-- Valeur et segment de chaque client
create or replace view erp.v_client_value as
with o as (
  select client_id, count(*)::int n, coalesce(sum(total_ttc), 0) amt, max((created_at at time zone 'Africa/Algiers')::date) last
  from erp.orders where status not in ('brouillon','annulee','retournee') group by client_id
), t as (
  select erp.setting_num('vip_min_amount', 50000) vip_amt, erp.setting_num('vip_min_orders', 5) vip_n,
         erp.setting_num('relance_after_days', 45) d1, erp.setting_num('sommeil_after_days', 120) d2, erp.setting_num('perdu_after_days', 270) d3
), v as (
  select c.id client_id, c.name, c.company, c.phone, c.wilaya, c.owner_id, c.marketing_opt_out, c.contact_pref,
    c.hist_orders + coalesce(o.n, 0) orders_total,
    c.hist_amount + coalesce(o.amt, 0) amount_total,
    greatest(c.hist_last, o.last) last_order,
    (select max(i.at) from erp.interactions i where i.client_id = c.id and i.kind in ('appel','whatsapp','sms','visite','email','relance')) last_contact
  from erp.clients c left join o on o.client_id = c.id
)
select v.*, erp.today() - v.last_order days_since,
  (v.orders_total > 0 and (v.amount_total >= t.vip_amt or v.orders_total >= t.vip_n)) is_vip,
  case
    when v.orders_total = 0 then 'prospect'
    when v.last_order is null then 'a_relancer'
    when erp.today() - v.last_order <= t.d1 then 'actif'
    when erp.today() - v.last_order <= t.d2 then 'a_relancer'
    when erp.today() - v.last_order <= t.d3 then 'sommeil'
    else 'perdu'
  end activity
from v, t
where erp.can('clients_view');

-- Nouveaux motifs de relance
alter table erp.followups drop constraint if exists followups_reason_check;
alter table erp.followups add constraint followups_reason_check check (reason in
  ('nouveau_prospect','devis_sans_reponse','reactivation','incident_livraison','retour_colis','solde','remboursement','reprise','autre',
   'remerciement','vip','cadeau','sommeil'));

-- Messages WhatsApp (ajoute les nouveaux modèles sans écraser ceux déjà personnalisés)
update erp.settings set value = '{
  "remerciement":"Bonjour {prenom}, merci pour votre confiance ! 🙏 Tout vous plaît sur votre commande {ref} ? Une photo de vos tenues portées nous ferait très plaisir. Et si quelqu''un autour de vous a besoin de textile personnalisé, nous serons ravis de l''accueillir de votre part.",
  "vip":"Bonjour {prenom}, ici {commercial} de Caractère. Vous faites partie de nos meilleurs clients, merci ! Avez-vous un projet en préparation (nouvelle saison, événement, équipe) ? Je vous prépare une proposition en priorité.",
  "cadeau":"Bonjour {prenom}, petit rappel : votre Carte Privilège Caractère vous donne droit à un T-shirt caractérisé offert sur votre prochaine commande 🎁. On vous prépare quelque chose ?",
  "sommeil":"Bonjour {prenom}, c''est Caractère (Aïn Benian) ! Ça fait longtemps 😊 Envoyez-nous votre logo et on vous fait une simulation gratuite sur nos nouveaux modèles (polos, gilets, sweats brodés), sans engagement."
}'::jsonb || value
where key = 'whatsapp_templates';
update erp.settings set value = jsonb_set(value, '{reactivation}', to_jsonb('Bonjour {prenom}, ici {commercial} de Caractère (Aïn Benian). Ça fait un moment ! Nous avons de nouveaux modèles (polos, gilets, sweats brodés). Avez-vous un besoin en ce moment ? Je peux vous envoyer une simulation gratuite avec votre logo.'::text))
where key = 'whatsapp_templates' and value->>'reactivation' like 'Bonjour {prenom}, ça fait un moment ! Nous avons de nouveaux modèles chez Caractère.%';

-- Génération quotidienne des relances (idempotente, plafonnée pour le marketing)
create or replace function erp.refresh_followups() returns integer
language plpgsql security definer set search_path = erp, pg_temp as $$
declare n int := 0; k int; days int := erp.setting_num('quote_followup_days', 3)::int;
  cap int := erp.setting_num('relances_max_jour', 20)::int; pause int := erp.setting_num('contact_pause_days', 30)::int; left_ int;
begin
  if not erp.can('clients_view') then return 0; end if;
  -- verrou : une seule génération à la fois (plusieurs pages ouvertes en même temps)
  perform pg_advisory_xact_lock(hashtext('erp.refresh_followups'));

  -- Devis sans réponse
  insert into erp.followups(client_id, quote_id, owner_id, due_date, reason, note)
  select q.client_id, q.id, q.owner_id, erp.today(), 'devis_sans_reponse', 'Devis ' || q.ref || ' envoyé le ' || to_char(q.sent_at at time zone 'Africa/Algiers', 'DD/MM')
  from erp.quotes q
  where q.status = 'envoye' and (q.sent_at at time zone 'Africa/Algiers')::date <= erp.today() - days
    and not exists (select 1 from erp.followups f where f.quote_id = q.id and (f.status = 'a_faire' or f.due_date > erp.today() - days));
  get diagnostics k = row_count; n := n + k;

  -- Remerciement 2 à 10 jours après la livraison (service, non plafonné)
  insert into erp.followups(client_id, order_id, owner_id, due_date, reason, note)
  select o.client_id, o.id, o.owner_id, erp.today(), 'remerciement', 'Livrée le ' || to_char(o.delivered_at at time zone 'Africa/Algiers', 'DD/MM')
  from erp.orders o
  where o.status in ('livree','retiree') and o.delivered_at between now() - interval '10 days' and now() - interval '2 days'
    and not exists (select 1 from erp.followups f where f.order_id = o.id and f.reason = 'remerciement');
  get diagnostics k = row_count; n := n + k;

  -- Marketing : plafond quotidien
  left_ := cap - (select count(*) from erp.followups where is_marketing and (created_at at time zone 'Africa/Algiers')::date = erp.today());
  if left_ <= 0 then return n; end if;

  with cand as (
    -- 1. cadeau Carte Privilège non utilisé depuis 3 semaines
    select c.id client_id, c.owner_id, 'cadeau' reason, 1 prio, 0::numeric amount, 'Cadeau disponible depuis le ' || to_char(min(b.issued_at) at time zone 'Africa/Algiers', 'DD/MM') note
    from erp.loyalty_benefits b join erp.loyalty_cards lc on lc.id = b.card_id join erp.clients c on c.id = lc.client_id
    where b.status = 'disponible' and b.issued_at < now() - interval '21 days'
    group by c.id, c.owner_id
    union all
    -- 2. VIP qui s'éloignent, 3. à relancer, 4. en sommeil (meilleurs clients d'abord)
    select v.client_id, v.owner_id,
      case when v.is_vip then 'vip' when v.activity = 'a_relancer' then 'reactivation' else 'sommeil' end,
      case when v.is_vip then 2 when v.activity = 'a_relancer' then 3 else 4 end,
      v.amount_total,
      v.orders_total || ' commande(s), ' || to_char(v.amount_total, 'FM999G999G999') || ' DA' ||
        coalesce(', dernière le ' || to_char(v.last_order, 'DD/MM/YYYY'), '')
    from erp.v_client_value v
    where v.activity in ('a_relancer','sommeil') or (v.is_vip and v.activity <> 'actif' and v.activity <> 'prospect')
  ), eligible as (
    select distinct on (cand.client_id) cand.* from cand join erp.clients c on c.id = cand.client_id
    where not c.marketing_opt_out and c.phone is not null
      and not exists (select 1 from erp.followups f where f.client_id = cand.client_id and f.status = 'a_faire')
      and not exists (select 1 from erp.followups f where f.client_id = cand.client_id and f.is_marketing and f.created_at > now() - make_interval(days => pause * 2))
      and not exists (select 1 from erp.interactions i where i.client_id = cand.client_id and i.at > now() - make_interval(days => pause)
                      and i.kind in ('appel','whatsapp','sms','visite','email','relance'))
      and not exists (select 1 from erp.orders o where o.client_id = cand.client_id and o.status in ('brouillon','confirmee','en_production','prete'))
    order by cand.client_id, cand.prio
  )
  insert into erp.followups(client_id, owner_id, due_date, reason, is_marketing, note)
  select client_id, owner_id, erp.today(), reason, true, note from eligible order by prio, amount desc limit left_;
  get diagnostics k = row_count; n := n + k;
  return n;
end $$;

-- Résultat d'une relance en un clic
create or replace function erp.quick_followup(p_id uuid, p_outcome text) returns void
language plpgsql security definer set search_path = erp, pg_temp as $$
declare f record;
begin
  perform erp.need('clients_edit');
  select * into f from erp.followups where id = p_id;
  if not found then raise exception 'Relance introuvable.'; end if;
  case p_outcome
    when 'commande' then perform erp.complete_followup(p_id, 'A passé commande', null, 'whatsapp');
    when 'interesse' then perform erp.complete_followup(p_id, 'Intéressé : à recontacter', erp.today() + 2, 'whatsapp');
    when 'plus_tard' then perform erp.complete_followup(p_id, 'Pas maintenant : relancer dans un mois', erp.today() + 30, 'whatsapp');
    when 'injoignable' then perform erp.complete_followup(p_id, 'Injoignable', erp.today() + 3, 'appel');
    when 'pas_interesse' then perform erp.complete_followup(p_id, 'Pas intéressé', null, 'whatsapp');
    when 'stop' then
      perform erp.complete_followup(p_id, 'Ne souhaite plus être contacté', null, 'whatsapp');
      update erp.clients set marketing_opt_out = true, opt_out_reason = coalesce(opt_out_reason, 'Demandé lors d''une relance'), updated_at = now() where id = f.client_id;
      update erp.followups set status = 'annule' where client_id = f.client_id and is_marketing and status = 'a_faire';
    else raise exception 'Résultat inconnu.';
  end case;
end $$;

-- Contact envoyé depuis une campagne (trace + pause de 30 jours pour ce client)
create or replace function erp.log_campaign_contact(p_client uuid, p_segment text) returns void
language plpgsql security definer set search_path = erp, pg_temp as $$
declare me uuid := erp.need('clients_edit');
begin
  insert into erp.interactions(client_id, staff_id, kind, summary)
  values (p_client, me, 'whatsapp', 'Campagne WhatsApp (' || coalesce(p_segment, 'clients') || ') : message envoyé');
end $$;

revoke all on function erp.quick_followup(uuid, text), erp.log_campaign_contact(uuid, text) from public, anon;
grant execute on function erp.quick_followup(uuid, text), erp.log_campaign_contact(uuid, text), erp.refresh_followups() to authenticated;
revoke all on erp.v_client_value from public, anon;
grant select on erp.v_client_value to authenticated;
