-- =====================================================================
--  Migration v2 — Départements et destinataires par essai
--  À exécuter UNE FOIS dans Supabase > SQL Editor, après schema.sql.
--  Les départements déjà inscrits (essais et utilisateurs) sont
--  convertis automatiquement. Peut être relancé sans danger.
-- =====================================================================

-- ---------- Nouvelles tables -----------------------------------------

create table if not exists public.departements (
  id       uuid primary key default gen_random_uuid(),
  nom      text not null,
  cree_le  timestamptz not null default now()
);
create unique index if not exists departements_nom_unique on public.departements (lower(nom));

create table if not exists public.membres_departement (
  departement_id  uuid not null references public.departements(id) on delete cascade,
  utilisateur_id  uuid not null references public.utilisateurs(id) on delete cascade,
  primary key (departement_id, utilisateur_id)
);

create table if not exists public.essais_destinataires (
  essai_id        uuid not null references public.essais(id) on delete cascade,
  utilisateur_id  uuid not null references public.utilisateurs(id) on delete cascade,
  primary key (essai_id, utilisateur_id)
);

alter table public.essais add column if not exists departement_id uuid references public.departements(id) on delete restrict;
alter table public.essais add column if not exists destinataires_choisis boolean not null default false;

-- ---------- Conversion des anciennes données -------------------------

do $$
begin
  if exists (select 1 from information_schema.columns
             where table_schema = 'public' and table_name = 'essais' and column_name = 'departement') then

    insert into public.departements (nom)
    select min(n) from (
      select trim(departement) as n from public.essais
      union all
      select trim(departement) from public.utilisateurs
    ) x
    where coalesce(n, '') <> ''
    group by lower(n)
    on conflict do nothing;

    update public.essais e set departement_id = d.id
      from public.departements d
     where lower(d.nom) = lower(trim(e.departement)) and e.departement_id is null;

    insert into public.membres_departement (departement_id, utilisateur_id)
    select d.id, u.id
      from public.utilisateurs u
      join public.departements d on lower(d.nom) = lower(trim(u.departement))
    on conflict do nothing;

    alter table public.essais drop column departement;
  end if;

  if exists (select 1 from information_schema.columns
             where table_schema = 'public' and table_name = 'utilisateurs' and column_name = 'departement') then
    alter table public.utilisateurs drop column departement;
  end if;
end $$;

alter table public.essais alter column departement_id set not null;

-- ---------- Fonctions mises à jour -----------------------------------

create or replace function public.normaliser_utilisateur()
returns trigger language plpgsql as $$
begin
  new.courriel := lower(trim(new.courriel));
  new.nom      := trim(new.nom);
  return new;
end $$;

create or replace function public.maj_essai()
returns trigger language plpgsql as $$
begin
  new.nom := trim(new.nom);
  new.maj_le := now();
  return new;
end $$;

create or replace function public.normaliser_departement()
returns trigger language plpgsql as $$
begin
  new.nom := trim(new.nom);
  if new.nom = '' then raise exception 'Le nom du département est requis.'; end if;
  return new;
end $$;

drop trigger if exists normaliser_departement on public.departements;
create trigger normaliser_departement
  before insert or update on public.departements
  for each row execute function public.normaliser_departement();

create or replace function public.marquer_fait(p_essai uuid, p_date date)
returns public.essais
language plpgsql security definer set search_path = public as $$
declare
  e          public.essais;
  prochaine  date;
  qui        text;
  nom_dep    text;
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

  select coalesce(nullif(u.nom, ''), u.courriel) into qui
  from public.utilisateurs u where u.courriel = public.courriel_courant();

  select d.nom into nom_dep from public.departements d where d.id = e.departement_id;

  insert into public.historique
    (essai_id, essai_nom, departement, date_realisation, echeance_prevue, enregistre_par)
  values
    (e.id, e.nom, coalesce(nom_dep, ''), p_date, e.prochaine_echeance, coalesce(qui, public.courriel_courant()));

  update public.essais
     set derniere_realisation = p_date,
         prochaine_echeance   = prochaine
   where id = p_essai
  returning * into e;

  return e;
end $$;

revoke all on function public.marquer_fait(uuid, date) from public, anon;
grant execute on function public.marquer_fait(uuid, date) to authenticated;

-- ---------- Sécurité -------------------------------------------------

alter table public.departements         enable row level security;
alter table public.membres_departement  enable row level security;
alter table public.essais_destinataires enable row level security;

do $$
declare t text;
begin
  foreach t in array array['departements', 'membres_departement', 'essais_destinataires'] loop
    execute format('drop policy if exists lire on public.%I', t);
    execute format('drop policy if exists ajouter on public.%I', t);
    execute format('drop policy if exists modifier on public.%I', t);
    execute format('drop policy if exists enlever on public.%I', t);
    execute format('create policy lire on public.%I for select to authenticated using (public.est_membre())', t);
    execute format('create policy ajouter on public.%I for insert to authenticated with check (public.est_admin())', t);
    execute format('create policy modifier on public.%I for update to authenticated using (public.est_admin()) with check (public.est_admin())', t);
    execute format('create policy enlever on public.%I for delete to authenticated using (public.est_admin())', t);
  end loop;
end $$;

grant select, insert, update, delete on public.departements, public.membres_departement, public.essais_destinataires to authenticated;
grant select on public.departements, public.membres_departement, public.essais_destinataires to service_role;
