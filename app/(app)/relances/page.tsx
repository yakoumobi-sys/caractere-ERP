import Link from "next/link";
import clsx from "clsx";
import { requireMe } from "@/lib/auth";
import { q, one, rpc } from "@/lib/erp";
import { Badge, Card, Empty, PageHeader } from "@/components/ui";
import { ActionForm, SubmitButton } from "@/components/forms";
import { quickFollowup, logCampaignContact, completeFollowup } from "@/app/actions/clients";
import { dzd, fdate, FOLLOWUP_REASON, SEGMENTS, sinceLabel, todayAlgiers } from "@/lib/format";
import { fillTemplate, waLink } from "@/lib/whatsapp";

export const dynamic = "force-dynamic";

const PRIO: Record<string, number> = { incident_livraison: 0, retour_colis: 0, vip: 1, cadeau: 2, remerciement: 3, devis_sans_reponse: 4, nouveau_prospect: 5, solde: 5, reactivation: 6, sommeil: 7 };
const OUTCOMES: [string, string, string][] = [
  ["commande", "🎉 A commandé", "bg-emerald-600 text-white"],
  ["interesse", "👍 Intéressé", "bg-brand-600 text-white"],
  ["plus_tard", "⏳ Plus tard", "bg-white text-slate-700 ring-1 ring-slate-300"],
  ["injoignable", "📵 Injoignable", "bg-white text-slate-700 ring-1 ring-slate-300"],
  ["pas_interesse", "Pas intéressé", "bg-white text-slate-500 ring-1 ring-slate-200"],
  ["stop", "Ne plus contacter", "bg-white text-red-600 ring-1 ring-red-200"],
];
const SEG_TEMPLATE: Record<string, string> = { vip: "vip", vip_relance: "vip", actif: "vip", a_relancer: "reactivation", sommeil: "sommeil", perdu: "sommeil", prospect: "nouveau_prospect" };
const SEG_WHERE: Record<string, string> = {
  vip: "is_vip",
  vip_relance: "is_vip and activity not in ('actif','prospect')",
  actif: "activity = 'actif'",
  a_relancer: "activity = 'a_relancer'",
  sommeil: "activity = 'sommeil'",
  perdu: "activity = 'perdu'",
  prospect: "activity = 'prospect'",
};

export default async function Relances({ searchParams }: { searchParams: { segment?: string } }) {
  const me = await requireMe("clients_view");
  const edit = me.can("clients_edit");
  await rpc(me, "refresh_followups");
  const today = todayAlgiers();
  const seg = SEG_WHERE[searchParams.segment || ""] ? searchParams.segment! : null;
  const [stats, todo, tpl, campaign, doneToday] = await Promise.all([
    one(me, `select ${Object.entries(SEG_WHERE).map(([k, w]) => `count(*) filter (where ${w})::int as ${k}, coalesce(sum(amount_total) filter (where ${w}),0)::float as ${k}_ca`).join(", ")} from erp.v_client_value`),
    q(me, "select f.*, v.amount_total, v.orders_total, v.last_order, v.days_since, v.is_vip from erp.v_followups f left join erp.v_client_value v on v.client_id = f.client_id where f.status = 'a_faire' and f.due_date <= $1 limit 300", [today]),
    one(me, "select value from erp.v_settings where key = 'whatsapp_templates'"),
    seg ? q(me, `select * from erp.v_client_value where ${SEG_WHERE[seg]} and not marketing_opt_out and phone is not null
        and (last_contact is null or last_contact < now() - interval '30 days') order by amount_total desc, last_order desc nulls last limit 60`) : [],
    one(me, "select count(*)::int n from erp.v_followups where status = 'fait' and (done_at at time zone 'Africa/Algiers')::date = $1", [today]),
  ]);
  const templates: Record<string, string> = tpl?.value || {};
  const first = (n: string) => (n || "").split(" ")[0];
  const message = (key: string, name: string, ref = "") => fillTemplate(templates[key] || templates.autre || "Bonjour {prenom}", { prenom: first(name), commercial: first(me.fullName), ref, solde: "" });
  todo.sort((a: any, b: any) => (PRIO[a.reason] ?? 9) - (PRIO[b.reason] ?? 9) || Number(b.amount_total || 0) - Number(a.amount_total || 0));

  return (
    <div className="space-y-5">
      <PageHeader title="Relances & fidélité" subtitle="Chaque jour, les bons clients à contacter, avec le message WhatsApp prêt à envoyer." />

      {/* Segments */}
      <div className="grid grid-cols-2 gap-3 sm:grid-cols-4 lg:grid-cols-7">
        {Object.entries(SEGMENTS).map(([k, s]) => (
          <Link key={k} href={`/relances?segment=${k}#campagne`} title={s.hint}
            className={clsx("rounded-2xl border bg-white p-3 shadow-[0_1px_3px_rgba(30,20,80,0.06)] transition hover:shadow-md", seg === k ? "border-brand-400 ring-2 ring-brand-100" : "border-slate-100")}>
            <div className="text-xs font-medium text-slate-500">{s.label}</div>
            <div className="mt-1 text-2xl font-bold text-slate-900">{stats?.[k] ?? 0}</div>
            <div className="text-[11px] text-slate-400">{k === "prospect" ? "à convertir" : dzd(stats?.[`${k}_ca`])}</div>
          </Link>
        ))}
      </div>

      {/* Relances du jour */}
      <Card title={`À contacter aujourd'hui (${todo.length})`} actions={<span className="text-xs text-slate-500">{doneToday?.n || 0} faite(s) aujourd'hui · 20 nouvelles relances marketing max par jour</span>}>
        {todo.length ? (
          <div className="divide-y divide-slate-100">
            {todo.map((f: any) => {
              const wa = waLink(f.client_phone, message(f.reason, f.client_name, f.order_ref || f.quote_ref || ""));
              return (
                <div key={f.id} className="py-3">
                  <div className="flex flex-wrap items-center gap-2">
                    <Link href={`/clients/${f.client_id}`} className="text-base font-semibold text-slate-900 hover:underline">{f.client_name}</Link>
                    <Badge tone={f.reason === "vip" || f.is_vip ? "violet" : f.reason === "incident_livraison" || f.reason === "retour_colis" ? "red" : f.reason === "cadeau" || f.reason === "remerciement" ? "green" : "amber"}>{FOLLOWUP_REASON[f.reason] || f.reason}</Badge>
                    {f.is_vip && f.reason !== "vip" && <Badge tone="violet">VIP</Badge>}
                    {(f.order_ref || f.quote_ref) && <span className="font-mono text-xs text-slate-500">{f.order_ref || f.quote_ref}</span>}
                    <span className="ml-auto text-xs text-slate-400">{f.due_date < today ? `prévue le ${fdate(f.due_date)} · ` : ""}{f.owner_name || ""}</span>
                  </div>
                  <div className="mt-0.5 text-sm text-slate-500">
                    {Number(f.orders_total) > 0 ? <>{f.orders_total} commande(s) · {dzd(f.amount_total)} · dernière {sinceLabel(f.days_since)}</> : f.note}
                  </div>
                  <div className="mt-2 flex flex-wrap gap-2">
                    {wa && <a href={wa} target="_blank" rel="noreferrer" className="rounded-lg bg-emerald-600 px-3 py-2 text-sm font-medium text-white hover:bg-emerald-700">💬 WhatsApp</a>}
                    {f.client_phone && <a href={`tel:${f.client_phone}`} className="rounded-lg border border-slate-300 px-3 py-2 text-sm text-slate-700">📞 Appeler</a>}
                  </div>
                  {edit && (
                    <div className="mt-2 flex flex-wrap items-center gap-1.5">
                      <span className="mr-1 text-xs text-slate-400">Résultat :</span>
                      {OUTCOMES.map(([k, label, cls]) => (
                        <ActionForm key={k} action={quickFollowup} className="inline-block">
                          <input type="hidden" name="id" value={f.id} /><input type="hidden" name="outcome" value={k} />
                          <SubmitButton variant="ghost" className={clsx("!px-2.5 !py-1.5 !text-xs", cls)} confirm={k === "stop" ? `${f.client_name} ne recevra plus de messages marketing. Confirmer ?` : undefined}>{label}</SubmitButton>
                        </ActionForm>
                      ))}
                      <details className="inline-block">
                        <summary className="cursor-pointer list-none rounded-lg px-2.5 py-1.5 text-xs text-slate-500 ring-1 ring-slate-200">Autre…</summary>
                        <ActionForm action={completeFollowup} className="mt-2 flex flex-wrap gap-2">
                          <input type="hidden" name="id" value={f.id} />
                          <input name="result" required placeholder="Résultat" className="rounded-lg border border-slate-300 px-2 py-1.5 text-sm" />
                          <input type="date" name="next_date" className="rounded-lg border border-slate-300 px-2 py-1.5 text-sm" title="Rappeler le…" />
                          <SubmitButton className="!py-1.5">OK</SubmitButton>
                        </ActionForm>
                      </details>
                    </div>
                  )}
                </div>
              );
            })}
          </div>
        ) : <Empty>Personne à relancer aujourd'hui. 🎉</Empty>}
      </Card>

      {/* Campagne par segment */}
      <div id="campagne">
        <Card title={seg ? `Campagne WhatsApp : ${SEGMENTS[seg].label}` : "Campagne WhatsApp"} actions={seg ? <Link href="/relances" className="text-xs text-brand-700">Fermer</Link> : null}>
          {!seg ? (
            <p className="text-sm text-slate-500">Touchez un groupe ci-dessus (par exemple <b>VIP à reconquérir</b>) pour envoyer un message à ses clients un par un. Les clients contactés depuis moins de 30 jours ou qui ont refusé les messages n'apparaissent pas.</p>
          ) : campaign.length ? (
            <>
              <p className="mb-2 rounded-xl bg-slate-50 px-3 py-2 text-xs text-slate-600">Message envoyé : « {message(SEG_TEMPLATE[seg], "{prénom}")} »</p>
              <div className="divide-y divide-slate-100">
                {campaign.map((c: any) => {
                  const wa = waLink(c.phone, message(SEG_TEMPLATE[seg], c.name));
                  return (
                    <div key={c.client_id} className="flex flex-wrap items-center gap-2 py-2.5">
                      <div className="min-w-0 flex-1">
                        <Link href={`/clients/${c.client_id}`} className="font-semibold text-slate-900 hover:underline">{c.name}</Link>
                        {c.is_vip && <span className="ml-1.5"><Badge tone="violet">VIP</Badge></span>}
                        <div className="text-xs text-slate-500">{c.orders_total} cde(s) · {dzd(c.amount_total)} · dernière {sinceLabel(c.days_since)}{c.wilaya ? ` · ${c.wilaya}` : ""}</div>
                      </div>
                      {wa && <a href={wa} target="_blank" rel="noreferrer" className="rounded-lg bg-emerald-600 px-3 py-2 text-sm font-medium text-white">💬 WhatsApp</a>}
                      {edit && (
                        <ActionForm action={logCampaignContact} className="inline-block">
                          <input type="hidden" name="client_id" value={c.client_id} /><input type="hidden" name="segment" value={SEGMENTS[seg].label} />
                          <SubmitButton variant="secondary">✓ Envoyé</SubmitButton>
                        </ActionForm>
                      )}
                    </div>
                  );
                })}
              </div>
            </>
          ) : <Empty>Tous les clients de ce groupe ont déjà été contactés ce mois-ci.</Empty>}
        </Card>
      </div>
    </div>
  );
}
