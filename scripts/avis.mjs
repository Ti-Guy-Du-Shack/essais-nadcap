// Avis courriel quotidiens — exécuté par GitHub Actions (.github/workflows/avis-courriel.yml)
//
// Envoie un courriel aux destinataires de chaque essai (tout son département,
// ou les personnes choisies dans l'essai) quand il est :
//   - à 5 jours de l'échéance (passe à l'orange)
//   - à 1 jour de l'échéance (dernier rappel)
//   - dû aujourd'hui (rouge)
//   - en retard (noir) : le 1er jour de retard, puis aux 7 jours — administrateurs en copie
// Si aucun destinataire n'existe pour un département, l'avis va aux administrateurs.

import nodemailer from 'nodemailer';

const env = process.env;
const requis = ['SUPABASE_URL', 'SUPABASE_SECRET_KEY', 'SMTP_HOST', 'SMTP_USER', 'SMTP_PASS'];
const manquants = requis.filter(k => !env[k]);
if (manquants.length) {
  console.error('Secrets manquants : ' + manquants.join(', '));
  process.exit(1);
}

const SIMULATION = String(env.DRY_RUN).toLowerCase() === 'true';
const URL_APP = env.APP_URL || '';
const FUSEAU = 'America/Toronto';
const base = env.SUPABASE_URL.replace(/\/+$/, '');

async function lire(table, requete) {
  const entetes = { apikey: env.SUPABASE_SECRET_KEY };
  // Ancienne clé « service_role » (JWT) : aussi dans l'en-tête Authorization
  if (env.SUPABASE_SECRET_KEY.startsWith('eyJ')) entetes.Authorization = `Bearer ${env.SUPABASE_SECRET_KEY}`;
  const rep = await fetch(`${base}/rest/v1/${table}?${requete}`, { headers: entetes });
  if (!rep.ok) throw new Error(`Lecture ${table} : ${rep.status} ${await rep.text()}`);
  return rep.json();
}

const aujourdhui = new Intl.DateTimeFormat('en-CA', { timeZone: FUSEAU }).format(new Date()); // AAAA-MM-JJ
const enJour = iso => { const [y, m, d] = iso.split('-').map(Number); return Date.UTC(y, m - 1, d) / 86400000; };
const MOIS = ['janv.', 'févr.', 'mars', 'avr.', 'mai', 'juin', 'juil.', 'août', 'sept.', 'oct.', 'nov.', 'déc.'];
const lisible = iso => { const [y, m, d] = iso.split('-').map(Number); return `${d} ${MOIS[m - 1]} ${y}`; };
const esc = s => String(s ?? '').replace(/[&<>"']/g, c => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));
const norm = s => String(s || '').trim().toLowerCase();

function declencheur(jours) {
  if (jours === 5) return { type: 'bientot', texte: 'Dans 5 jours', couleur: '#e5870b' };
  if (jours === 1) return { type: 'bientot', texte: 'Demain', couleur: '#e5870b' };
  if (jours === 0) return { type: 'auj', texte: "Aujourd'hui", couleur: '#d62828' };
  if (jours < 0 && (jours === -1 || (-jours) % 7 === 0)) return { type: 'retard', texte: `EN RETARD de ${-jours} j`, couleur: '#111111' };
  return null;
}

const essais = await lire('essais', 'select=*,essais_destinataires(utilisateur_id)&actif=eq.true&prochaine_echeance=not.is.null');
const departements = await lire('departements', 'select=*');
const membres = await lire('membres_departement', 'select=*');
const utilisateurs = await lire('utilisateurs', 'select=*');
const parId = new Map(utilisateurs.map(u => [u.id, u]));
const nomDep = new Map(departements.map(d => [d.id, d.nom]));
const recoit = u => u && u.actif && u.recoit_avis;
const admins = utilisateurs.filter(u => recoit(u) && u.role === 'admin');

// destinataire (courriel) -> { personne, items[] }
const envois = new Map();
function ajouter(p, item) {
  if (!envois.has(p.courriel)) envois.set(p.courriel, { personne: p, items: [] });
  const liste = envois.get(p.courriel).items;
  if (!liste.some(i => i.essai.id === item.essai.id)) liste.push(item);
}

for (const e of essais) {
  const jours = enJour(e.prochaine_echeance) - enJour(aujourdhui);
  const d = declencheur(jours);
  if (!d) continue;
  e.departement = nomDep.get(e.departement_id) || '';
  const item = { essai: e, jours, ...d };
  const ids = e.destinataires_choisis
    ? (e.essais_destinataires || []).map(x => x.utilisateur_id)
    : membres.filter(m => m.departement_id === e.departement_id).map(m => m.utilisateur_id);
  const cibles = ids.map(id => parId.get(id)).filter(recoit);
  (cibles.length ? cibles : admins).forEach(p => ajouter(p, item));
  if (d.type === 'retard') admins.forEach(p => ajouter(p, item));
}

if (!envois.size) {
  console.log(`${aujourdhui} : aucun avis à envoyer.`);
  process.exit(0);
}

const transport = nodemailer.createTransport({
  host: env.SMTP_HOST,
  port: Number(env.SMTP_PORT || 465),
  secure: Number(env.SMTP_PORT || 465) === 465,
  auth: { user: env.SMTP_USER, pass: env.SMTP_PASS },
});
const expediteur = env.SMTP_FROM || `Suivi des essais <${env.SMTP_USER}>`;

let erreurs = 0;
for (const { personne, items } of envois.values()) {
  items.sort((a, b) => a.jours - b.jours);
  const nbRetard = items.filter(i => i.type === 'retard').length;
  const sujet = `${nbRetard ? '⚠ EN RETARD — ' : ''}Essais périodiques : ${items.length} essai${items.length > 1 ? 's' : ''} à surveiller`;

  const lignes = items.map(i => `
    <tr>
      <td style="padding:8px 10px;border-bottom:1px solid #e3e7ec"><b>${esc(i.essai.nom)}</b>${i.essai.reference ? `<br><span style="font-size:13px">Réf. : <b>${esc(i.essai.reference)}</b></span>` : ''}<br><span style="color:#5f6f80;font-size:13px">${esc(i.essai.departement)}</span></td>
      <td style="padding:8px 10px;border-bottom:1px solid #e3e7ec">${lisible(i.essai.prochaine_echeance)}</td>
      <td style="padding:8px 10px;border-bottom:1px solid #e3e7ec"><span style="background:${i.couleur};color:#fff;padding:4px 9px;border-radius:12px;font-weight:bold;font-size:13px;white-space:nowrap">${esc(i.texte)}</span></td>
    </tr>`).join('');

  const html = `
  <div style="font-family:Segoe UI,Arial,sans-serif;color:#1b2a3a;max-width:620px">
    <p>Bonjour ${esc(personne.nom)},</p>
    <p>Les essais suivants requièrent votre attention afin de respecter les échéances de qualification :</p>
    <table style="border-collapse:collapse;width:100%;font-size:14px">
      <tr style="background:#f3f6f9;text-align:left"><th style="padding:8px 10px">Essai</th><th style="padding:8px 10px">Échéance</th><th style="padding:8px 10px">Statut</th></tr>
      ${lignes}
    </table>
    ${URL_APP ? `<p style="margin-top:18px"><a href="${esc(URL_APP)}" style="background:#1d5fa8;color:#fff;padding:10px 16px;border-radius:8px;text-decoration:none;font-weight:bold">Ouvrir le tableau de bord</a></p>` : ''}
    <p style="color:#5f6f80;font-size:12px;margin-top:22px">Avis automatique — une fois l'essai réalisé, marquez-le « Fait » dans le tableau de bord pour arrêter les rappels.</p>
  </div>`;

  const texte = `Bonjour ${personne.nom},\n\nEssais à surveiller :\n` +
    items.map(i => `- ${i.essai.nom}${i.essai.reference ? ` [Réf. ${i.essai.reference}]` : ''} (${i.essai.departement}) — échéance ${lisible(i.essai.prochaine_echeance)} — ${i.texte}`).join('\n') +
    (URL_APP ? `\n\nTableau de bord : ${URL_APP}` : '') + '\n';

  if (SIMULATION) {
    console.log(`[SIMULATION] À : ${personne.courriel} | ${sujet}\n${texte}`);
    continue;
  }
  try {
    await transport.sendMail({ from: expediteur, to: personne.courriel, subject: sujet, text: texte, html });
    console.log(`Envoyé à ${personne.courriel} (${items.length} essai(s))`);
  } catch (err) {
    erreurs++;
    console.error(`Échec pour ${personne.courriel} : ${err.message}`);
  }
}

if (erreurs) process.exit(1);
