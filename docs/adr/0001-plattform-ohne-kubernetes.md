# ADR 0001 – Plattform: Supabase, Next.js und Container statt Kubernetes

- Status: angenommen
- Datum: 2026-12-03

## Kontext

Die App braucht Auth, Postgres mit Vektorsuche, Dateiablage, eine Job-Queue, eine Web-App mit Streaming-Chat und
Worker für die Verarbeitung von Quellen. Sie soll lokal laufen, für viele Nutzer skalieren und von einem kleinen
Team betrieben werden.

## Entscheidung

- **Supabase** für Auth, Postgres + pgvector, Storage und Queue (pgmq). Mandantentrennung über Row Level Security.
- **Next.js** als eine App (UI und Chat-API) – lokal als Container, in der Cloud auf Vercel.
- **Worker** als gehärtete Container ohne eingehende Ports; lokal per Docker, in der Cloud in einer Auto Scaling Group.
- **Kein Kubernetes.**

## Begründung

- Jede der Fähigkeiten oben gibt es als verwalteten Dienst. Ein eigener Cluster würde Betriebsaufwand (Upgrades,
  Ingress, Operatoren, Policies) erzeugen, ohne für diese Last einen Vorteil zu bringen.
- Weniger bewegliche Teile heißen weniger, aber gründlich getestete Sicherheitsgrenzen: RLS, Container-Härtung,
  Netz ohne eingehende Ports für Worker.
- Skalierung: App zustandslos (Vercel skaliert automatisch), Worker horizontal an der Queue, Datenbank über
  Supabase-Compute, Pooler und Read Replicas.

## Wann sich das ändert

Kubernetes (z. B. EKS mit KEDA) wird interessant, wenn mehrere Dutzend Dienste mit eigenem Release-Takt
entstehen, eigene GPU-Inferenz im Cluster betrieben werden soll oder Arbeitslasten nicht mehr in die
Grenzen von Vercel/Supabase passen.
