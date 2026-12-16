# Surface – Ubuntu compatibility audit

Diagnostic interactif pour Microsoft Surface Intel, notamment Surface Pro 10 Wi-Fi et 5G. Compatible avec une session Ubuntu Live USB, sans installation de paquets ni modification des partitions.

## Utilisation

Depuis Windows, télécharger le [script](surface-ubuntu-compatibility.sh) sur une seconde clé USB. Démarrer Ubuntu en mode **Try Ubuntu**, copier le script dans le dossier personnel de la session Live, puis ouvrir un terminal dans ce dossier.

```bash
bash surface-ubuntu-compatibility.sh
```

Option sans interaction : `bash surface-ubuntu-compatibility.sh --auto-only`. Pour autoriser la lecture des messages noyau protégés, exécuter facultativement `sudo -v` avant le script (ne pas lancer le script entier avec sudo).

Prévoir un clavier/souris USB de secours. Ne jamais retirer le support de démarrage. Les instructions interactives sont en anglais. À chaque étape, réaliser le test physique puis répondre o (OK), p (partiel), k (KO), n (non testé), a (non applicable), q (terminer). Une observation facultative est enregistrée.

## Résultats

Le rapport texte horodaté est créé dans le dossier courant avec des permissions privées. Copier le fichier vers un autre support avant de suspendre ou redémarrer la session Live. Vérifier et anonymiser son contenu avant partage : les journaux et noms de périphériques peuvent contenir des identifiants. Aucun envoi automatique.

Les commandes indisponibles sont signalées ; aucune installation automatique. La détection d'un périphérique ou d'un pilote ne prouve pas son fonctionnement. Les tests critiques (clavier, touchpad, Wi-Fi interne, batterie, recharge, température, veille, arrêt) doivent être évalués avant toute migration. L'arrêt/redémarrage est testé séparément après sauvegarde. Aucun test de charge agressif ni suspension automatique.

Les résultats reflètent uniquement le noyau et les firmwares de la session testée. Un nouveau test avec une version différente ou le noyau Linux Surface peut donner d'autres résultats.

Version initiale : validation matérielle à effectuer sur les appareils concernés.

## Références

- [Linux Surface](https://github.com/linux-surface/linux-surface)
- [Ubuntu Desktop](https://ubuntu.com/download/desktop)
