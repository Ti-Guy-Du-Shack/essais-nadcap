-- =====================================================================
--  Migration v3 — No de référence / bon de travail
--  À exécuter UNE FOIS dans Supabase > SQL Editor, après migration-v2.sql.
--  Peut être relancé sans danger. Les données existantes ne changent pas.
--
--  - essais.reference     : numéro de la prochaine réalisation planifiée
--  - historique.reference : numéro conservé pour chaque réalisation
--  « Fait » copie le numéro dans l'historique, puis le vide pour la
--  prochaine échéance (un nouveau numéro par réalisation).
-- =====================================================================

alter table public.essais     add column if not exists reference text;
alter table public.historique add column if not exists reference text;

-- Numéro nettoyé (espaces) et vide -> null
create or replace function public.maj_essai()
returns trigger language plpgsql as $$
begin
  new.nom := trim(new.nom);
  new.reference := nullif(trim(coalesce(new.reference, '')), '');
  new.maj_le := now();
  return new;
end $$;

-- Remplace l'ancienne version à 2 paramètres
drop function if exists public.marquer_fait(uuid, date);

create or replace function public.marquer_fait(p_essai uuid, p_date date, p_reference text default null)
returns public.essais
language plpgsql security definer set search_path = public as $$
declare
  e          public.essais;
  prochaine  date;
  qui        text;
  nom_dep    text;
  ref        text;
begin
  if not public.est_membre() then
    raise exception 'Accès refusé';
  end if;

  if p_date is null or p_date > (now() at time zone 'America/Toronto')::date then
    raise exception 'La date de réalisation ne peut pas être dans le futur.';
  end if;

  select * into e from public.essais where id = p_essai for update;
  if not found then
    raise exception 'Essai introuvable';
  end if;

  if e.frequence_nb is not null then
    prochaine := (p_date + case e.frequence_unite
      when 'jour'    then make_interval(days   => e.frequence_nb)
      when 'semaine' then make_interval(weeks  => e.frequence_nb)
      when 'mois'    then make_interval(months => e.frequence_nb)
      else                make_interval(years  => e.frequence_nb)
    end)::date;
  else
    prochaine := null;
  end if;

  ref := coalesce(nullif(trim(coalesce(p_reference, '')), ''), e.reference);

  select coalesce(nullif(u.nom, ''), u.courriel) into qui
  from public.utilisateurs u where u.courriel = public.courriel_courant();

  select d.nom into nom_dep from public.departements d where d.id = e.departement_id;

  insert into public.historique
    (essai_id, essai_nom, departement, date_realisation, echeance_prevue, enregistre_par, reference)
  values
    (e.id, e.nom, coalesce(nom_dep, ''), p_date, e.prochaine_echeance, coalesce(qui, public.courriel_courant()), ref);

  update public.essais
     set derniere_realisation = p_date,
         prochaine_echeance   = prochaine,
         -- essai périodique : nouveau numéro à inscrire pour la prochaine fois
         reference            = case when prochaine is null then ref else null end
   where id = p_essai
  returning * into e;

  return e;
end $$;

revoke all on function public.marquer_fait(uuid, date, text) from public, anon;
grant execute on function public.marquer_fait(uuid, date, text) to authenticated;

-- Recharge le cache de l'API pour voir les nouvelles colonnes tout de suite
notify pgrst, 'reload schema';
