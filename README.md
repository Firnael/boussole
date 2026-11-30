# Boussole

Addon WoW Forever : une boussole en ruban en haut de l'écran, qui suit l'orientation de ton
personnage.

## Fonctionnalités

- **Points cardinaux** (N, E, S, O et intermédiaires), avec un défilement fluide.
- **Repères** : le repère de la carte, la quête suivie (celle en jaune) et les repères TomTom.
  La distance s'affiche au-dessus du repère suivi. Un repère suivi qui passe dans ton dos attend
  au bord du ruban, du côté où tourner.
- **Services** que tu suis sur la minimap : maîtres de vol et, avec QuestieDB, aubergistes,
  banquiers, commissaires-priseurs, maîtres des écuries, réparateurs et boîtes aux lettres. Seul
  le plus proche de chaque type s'affiche, à moins de 500 m.
- Le nom et la distance du point que tu regardes s'affichent sous le ruban.

Ça marche sans réglage.

## Prérequis

Aucun. Les deux addons suivants sont optionnels :

- **[QuestieDB](https://github.com/Questie/QuestieDB)** : les services autres que les maîtres de
  vol. Prendre le zip « Forever ».
- **TomTom** : ses repères apparaissent sur le ruban.

## Installation

1. Copier le dossier `Boussole` dans `<dossier du jeu>/_forever_/Interface/AddOns/`.
2. Relancer le jeu, ou `/reload` s'il tourne déjà.

## Commandes

| Commande | Effet |
|---|---|
| `/boussole deplacer` | Débloque la boussole pour la glisser à la souris, puis la reverrouille |
| `/boussole taille <50-200>` | Taille en pourcentage |
| `/boussole services` | Affiche ou masque les services |
| `/boussole reset` | Position et taille par défaut |
| `/boussole etat` | Ce que la boussole voit : carte, position, repères, services, erreurs éventuelles |

## Licence

MIT, voir [LICENSE](LICENSE).
