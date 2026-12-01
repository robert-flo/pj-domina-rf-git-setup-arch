# AGENTS.md

Repo de empaquetado Arch del dúo `pj-domina-rf-git-setup` / `pj-domina-rf-git-setup-arch`.
Hijo `-arch` de pj-template-arch en modo dependencia: la fuente del paquete vive en
`pj-domina-rf-git-setup` (anclada a su último tag estable vN.N) y la plantilla genera
el Makefile, `pa`, los scripts y los workflows (cron de update `25 6 * * *`, ci, caller
de sync); el launcher `git-setup` de `/usr/bin` sigue vendido en este repo. El contenido
previo a la estandarización vive en la rama `legacy` (solo lectura).

## Pruebas por capacidad

Las pruebas se definen por lo que el entorno del agente permite, nunca por su
identidad. El piso es el mismo para todos; lo que cambia es lo que cada entorno
puede agregar encima.

- El WK NUNCA instala: `pacman -U` está prohibido en la PC de Roberto; pacman
  queda limpio para su prueba final (`pacman -Syu` sobre el paquete publicado).
- Piso para todos: el CI del -arch verifica la instalación en contenedor Arch;
  Evidence declara qué corrió y qué quedó al CI.

### Sondeo del entorno

Antes de probar, el agente sondea lo que tiene a mano (pacman, makepkg,
permisos) y elige el camino más completo que su entorno permita, sin descartar
pruebas ni obligarlas al 100%:

1. ¿Hay `makepkg` y permisos para construir sin tocar pacman? → construye con
   `make build` (makepkg -s, nunca -i ni -si) y corre los tests del repo.
2. ¿No hay `makepkg` o el entorno no puede construir? → corre los tests offline
   del repo (`bash tests/test-package-workflow.sh`,
   `bash tests/test-upstream-automation.sh`) y deja la construcción y la
   instalación al CI.

En ningún caso `pacman -U`, `pacman -S`, `make install` ni `make reinstall`
corren fuera del contenedor de CI.

### Declaración en Evidence

Todo PR declara al final de Evidence, con este formato:

- Corrido: los comandos que corrieron en el entorno del agente, con resultado.
- Al CI: la verificación que queda para el run post-merge (construcción,
  `pacman -U` en contenedor, instalación).
- Motivo del entorno: una línea cuando algo no corrió acá (sin makepkg, sin
  root, dash sin sustitución de proceso, etc.).

Si el entorno permitió todo, la línea de motivo se omite; el piso del CI
siempre queda declarado.
