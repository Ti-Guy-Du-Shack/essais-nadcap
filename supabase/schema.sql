-- =====================================================================
--  Suivi des essais périodiques — schéma Supabase
--  À coller dans Supabase > SQL Editor > New query, puis « Run ».
--  AVANT d'exécuter : remplacez votre nom et votre courriel à la fin
--  du fichier (section « PREMIER ADMINISTRATEUR »).
--  ENSUITE : exécutez aussi migration-v2.sql (départements),
--  puis migration-v3.sql (no de référence).
-- =====================================================================

-- ---------- Tables ---------------------------------------------------

create table if not exists public.utilisateurs (
  id           uuid primary key default gen_random_uuid(),
  nom          text not null,
  courriel     text not null unique,
  departement  text not null default '',
  role         text not null default 'utilisateur'
               check (role in ('admin', 'utilisateur')),
  recoit_avis  boolean not null default true,
  actif        boolean not null default true,
  cree_le      timestamptz not null default now()
);

create table if not exists public.essais (
  id                    uuid primary key default gen_random_uuid(),
  nom                   text not null,
  departement           text not null,
  frequence_nb          integer check (frequence_nb is null or frequence_nb > 0),
  frequence_unite       text check (frequence_unite in ('jour', 'semaine', 'mois', 'annee')),
  prochaine_echeance    date,
  derniere_realisation  date,
  actif                 boolean not null default true,
  cree_le               timestamptz not null default now(),
  maj_le                timestamptz not null default now(),
  constraint frequence_complete check (
    (frequence_nb is null and frequence_unite is null) or
    (frequence_nb is not null and frequence_unite is not null)
  )
);

create table if not exists public.historique (
  id                uuid primary key default gen_random_uuid(),
  essai_id          uuid references public.essais(id) on delete set null,
  essai_nom         text not null,
  departement       text not null,
  date_realisation  date not null,
  echeance_prevue   date,
  enregistre_par    text not null,
  enregistre_le     timestamptz not null default now()
);

create index if not exists essais_echeance_idx on public.essais (prochaine_echeance);
create index if not exists historique_date_idx on public.historique (date_realisation desc);

-- ---------- Fonctions d'accès ----------------------------------------

create or replace function public.courriel_courant()
returns text language sql stable as $$
  select lower(coalesce(auth.jwt() ->> 'email', ''))
$$;

create or replace function public.est_membre()
returns boolean language sql stable security definer set search_path = public as $$
  select exists (
    select 1 from public.utilisateurs
    where courriel = public.courriel_courant() and actif
  )
$$;

create or replace function public.est_admin()
returns boolean language sql stable security definer set search_path = public as $$
  select exists (
    select 1 from public.utilisateurs
    where courriel = public.courriel_courant() and actif and role = 'admin'
  )
$$;

-- ---------- Déclencheurs ---------------------------------------------

-- Courriels toujours en minuscules, sans espaces
create or replace function public.normaliser_utilisateur()
returns trigger language plpgsql as $$
begin
  new.courriel    := lower(trim(new.courriel));
  new.nom         := trim(new.nom);
  new.departement := trim(new.departement);
  return new;
end $$;

drop trigger if exists normaliser_utilisateur on public.utilisateurs;
create trigger normaliser_utilisateur
  before insert or update on public.utilisateurs
  for each row execute function public.normaliser_utilisateur();

-- Il doit toujours rester au moins un administrateur actif
create or replace function public.proteger_dernier_admin()
returns trigger language plpgsql as $$
begin
  if old.role = 'admin' and old.actif and
     (tg_op = 'DELETE' or new.role <> 'admin' or not new.actif) then
    if (select count(*) from public.utilisateurs
        where role = 'admin' and actif and id <> old.id) = 0 then
      raise exception 'Impossible : il doit rester au moins un administrateur actif.';
    end if;
  end if;
  if tg_op = 'DELETE' then return old; end if;
  return new;
end $$;

drop trigger if exists proteger_dernier_admin on public.utilisateurs;
create trigger proteger_dernier_admin
  before update or delete on public.utilisateurs
  for each row execute function public.proteger_dernier_admin();

-- Date de mise à jour des essais
create or replace function public.maj_essai()
returns trigger language plpgsql as $$
begin
  new.nom := trim(new.nom);
  new.departement := trim(new.departement);
  new.maj_le := now();
  return new;
end $$;

drop trigger if exists maj_essai on public.essais;
create trigger maj_essai
  before insert or update on public.essais
  for each row execute function public.maj_essai();

-- Seules les personnes inscrites dans « utilisateurs » peuvent créer un compte
create or replace function public.verifier_inscription()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if not exists (
    select 1 from public.utilisateurs
    where courriel = lower(new.email) and actif
  ) then
    raise exception 'Courriel non autorisé';
  end if;
  return new;
end $$;

drop trigger if exists verifier_inscription on auth.users;
create trigger verifier_inscription
  before insert on auth.users
  for each row execute function public.verifier_inscription();

-- ---------- Marquer un essai comme fait ------------------------------
-- Accessible à tous les membres. Calcule la prochaine échéance
-- à partir de la date de réalisation et garde une trace.

create or replace function public.marquer_fait(p_essai uuid, p_date date)
returns public.essais
language plpgsql security definer set search_path = public as $$
declare
  e          public.essais;
  prochaine  date;
  qui        text;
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
    prochaine := null;   -- essai ponctuel : complété
  end if;

  select coalesce(nullif(u.nom, ''), u.courriel) into qui
  from public.utilisateurs u where u.courriel = public.courriel_courant();

  insert into public.historique
    (essai_id, essai_nom, departement, date_realisation, echeance_prevue, enregistre_par)
  values
    (e.id, e.nom, e.departement, p_date, e.prochaine_echeance, coalesce(qui, public.courriel_courant()));

  update public.essais
     set derniere_realisation = p_date,
         prochaine_echeance   = prochaine
   where id = p_essai
  returning * into e;

  return e;
end $$;

revoke all on function public.marquer_fait(uuid, date) from public, anon;
grant execute on function public.marquer_fait(uuid, date) to authenticated;

-- ---------- Sécurité (Row Level Security) ----------------------------

alter table public.utilisateurs enable row level security;
alter table public.essais       enable row level security;
alter table public.historique   enable row level security;

drop policy if exists u_lire     on public.utilisateurs;
drop policy if exists u_ajouter  on public.utilisateurs;
drop policy if exists u_modifier on public.utilisateurs;
drop policy if exists u_enlever  on public.utilisateurs;
create policy u_lire     on public.utilisateurs for select to authenticated using (public.est_membre());
create policy u_ajouter  on public.utilisateurs for insert to authenticated with check (public.est_admin());
create policy u_modifier on public.utilisateurs for update to authenticated using (public.est_admin()) with check (public.est_admin());
create policy u_enlever  on public.utilisateurs for delete to authenticated using (public.est_admin());

drop policy if exists e_lire     on public.essais;
drop policy if exists e_ajouter  on public.essais;
drop policy if exists e_modifier on public.essais;
drop policy if exists e_enlever  on public.essais;
create policy e_lire     on public.essais for select to authenticated using (public.est_membre());
create policy e_ajouter  on public.essais for insert to authenticated with check (public.est_admin());
create policy e_modifier on public.essais for update to authenticated using (public.est_admin()) with check (public.est_admin());
create policy e_enlever  on public.essais for delete to authenticated using (public.est_admin());

drop policy if exists h_lire on public.historique;
create policy h_lire on public.historique for select to authenticated using (public.est_membre());
-- (aucune écriture directe : l'historique passe seulement par marquer_fait)

-- ---------- Permissions des rôles -----------------------------------
-- Les nouveaux projets Supabase ne donnent plus ces droits automatiquement.
-- (La sécurité ligne par ligne ci-dessus s'applique toujours.)

grant usage on schema public to authenticated, service_role;
grant select, insert, update, delete on public.utilisateurs, public.essais to authenticated;
grant select on public.historique to authenticated;
grant select on public.utilisateurs, public.essais, public.historique to service_role;
grant execute on function public.courriel_courant(), public.est_membre(), public.est_admin() to authenticated;

-- =====================================================================
--  PREMIER ADMINISTRATEUR — remplacez par votre nom et votre courriel
-- =====================================================================
insert into public.utilisateurs (nom, courriel, departement, role)
values ('Votre nom', 'votre.courriel@exemple.com', 'Laboratoire', 'admin')
on conflict (courriel) do nothing;
