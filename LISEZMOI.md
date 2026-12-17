# Suivi des essais périodiques — installation

Tableau de bord web (GitHub Pages) + base de données commune (Supabase) + avis courriel quotidiens (GitHub Actions).

## Contenu

| Fichier | Rôle |
|---|---|
| `index.html` | L'application (tableau de bord, utilisateurs, historique) |
| `supabase/schema.sql` | Création de la base, de la sécurité et du premier administrateur |
| `supabase/migration-v2.sql` | Départements et destinataires par essai (à exécuter après `schema.sql`) |
| `supabase/migration-v3.sql` | No de référence / bon de travail par réalisation (à exécuter après `migration-v2.sql`) |
| `scripts/avis.mjs` | Script qui envoie les avis courriel |
| `.github/workflows/avis-courriel.yml` | Lance le script chaque matin vers 6 h |

## Codes de couleur

- 🟢 **Vert** : plus de 5 jours avant l'échéance
- 🟠 **Orange** : de 1 à 5 jours
- 🔴 **Rouge** : échéance aujourd'hui
- ⚫ **Noir** : en retard

## Avis courriel envoyés

À 5 jours, à 1 jour, le jour même, puis en retard (1er jour de retard et ensuite aux 7 jours).
Destinataires, choisis dans chaque essai :
- **Tout le département** (par défaut) : tous les membres du département de l'essai;
- **Personnes choisies** : seulement les personnes cochées.

Seuls les utilisateurs actifs avec « Avis » coché reçoivent des courriels. Les **administrateurs** reçoivent aussi tous les retards, ainsi que les avis d'un essai sans destinataire.

---

## 1. Supabase (base de données)

1. Créez un compte sur <https://supabase.com>, puis un **nouveau projet** (région : *Canada (Central)*).
2. Ouvrez `supabase/schema.sql`, remplacez à la fin **`Votre nom`** et **`votre.courriel@exemple.com`** par les vôtres.
3. Dans Supabase : **SQL Editor → New query**, collez tout le fichier, cliquez **Run**.
   Faites ensuite la même chose avec `supabase/migration-v2.sql`, puis `supabase/migration-v3.sql`.
4. **Authentication → URL Configuration** :
   - *Site URL* : l'adresse GitHub Pages de l'app (ex. `https://ti-guy-du-shack.github.io/essais/`)
   - *Redirect URLs* : ajoutez la même adresse.
5. **Courriels de connexion** (confirmation de compte, mot de passe oublié). Le service courriel intégré de Supabase est très limité. Deux choix :
   - **Recommandé** : *Authentication → Emails → SMTP Settings* → activez le SMTP personnalisé avec le même compte Gmail que pour les avis (étape 3 plus bas).
   - **Plus simple** : *Authentication → Sign In / Providers → Email* → désactivez **Confirm email**. Seuls les courriels ajoutés par un administrateur peuvent créer un compte de toute façon. (Le « mot de passe oublié » exige toutefois le SMTP.)
6. Notez dans **Project Settings → API Keys** (ou *Data API*) :
   - l'**URL du projet**
   - la **clé publique** (*anon* ou *publishable*) → va dans `index.html`
   - la **clé secrète** (*service_role* ou *secret*) → va **seulement** dans les secrets GitHub. Ne la mettez jamais dans `index.html`.

## 2. Configurer l'application

En haut du `<script>` dans `index.html` :

```js
const SUPABASE_URL = 'https://VOTRE-PROJET.supabase.co';
const SUPABASE_KEY = 'VOTRE_CLE_PUBLIQUE';
```

La clé publique peut être visible sans risque : toutes les règles d'accès sont dans la base.

## 3. GitHub

1. Créez un dépôt (ex. `essais`) et téléversez **tous** les fichiers en gardant les dossiers.
   Si le dossier `.github` ne passe pas au glisser-déposer : *Add file → Create new file*, tapez le nom
   `.github/workflows/avis-courriel.yml` et collez le contenu.
2. **Settings → Pages** : *Deploy from a branch* → `main` / `(root)`.
3. **Settings → Secrets and variables → Actions → New repository secret** :

| Secret | Valeur |
|---|---|
| `SUPABASE_URL` | URL du projet Supabase |
| `SUPABASE_SECRET_KEY` | clé secrète Supabase |
| `SMTP_HOST` | `smtp.gmail.com` |
| `SMTP_PORT` | `465` |
| `SMTP_USER` | votre adresse Gmail |
| `SMTP_PASS` | un **mot de passe d'application** Gmail (Compte Google → Sécurité → Validation en 2 étapes → Mots de passe des applications) |
| `SMTP_FROM` | *(facultatif)* ex. `Suivi des essais <votre@gmail.com>` |
| `APP_URL` | *(facultatif)* adresse GitHub Pages, pour le bouton dans le courriel |

4. **Tester** : onglet **Actions → Avis courriel des essais → Run workflow**, « Simulation » coché.
   Le journal affiche les courriels qui seraient envoyés. Décochez « Simulation » pour un vrai envoi.

## 4. Première utilisation

1. Ouvrez l'app → **Première connexion** → votre courriel (celui du SQL) + un mot de passe.
2. Onglet **Utilisateurs** → ajoutez les personnes (nom, courriel, rôle).
   Chacune fait ensuite « Première connexion » avec son courriel.
3. Onglet **Départements** → créez les départements et cochez leurs membres (une personne peut être dans plusieurs).
4. **+ Ajouter un essai** : nom, département, fréquence, échéance, et qui reçoit les avis.

## Rôles

- **Administrateur** : gère les essais, les départements et les utilisateurs.
- **Utilisateur** : consulte le tableau de bord et marque les essais « Fait ».

**No de référence / bon de travail** : facultatif, inscrit dans « Modifier » (ou au moment de « Fait »). Il s'affiche au tableau de bord et dans les avis courriel. Quand l'essai est marqué « Fait », le numéro est gardé dans l'historique et le champ se vide pour la prochaine échéance.

« Fait » enregistre la date dans l'historique et calcule la prochaine échéance **à partir de la date de réalisation**. Un administrateur peut toujours corriger l'échéance avec « Modifier ».

## À savoir

- GitHub met en pause les tâches planifiées d'un dépôt sans activité depuis 60 jours (il envoie un courriel). Il suffit de les réactiver dans l'onglet *Actions*.
- Le forfait gratuit de Supabase met en pause un projet inactif pendant 7 jours. La lecture quotidienne faite par les avis suffit normalement à le garder actif.
- Pour enlever l'accès à quelqu'un : décochez **Actif** ou supprimez la personne. Son accès est coupé immédiatement.
