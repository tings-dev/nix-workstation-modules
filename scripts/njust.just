# Fast-forward the checkout to its upstream, then activate this host
update:
    @fastForwardCommand@
    @switchCommand@

# Activate this host using the current checkout and pinned inputs
switch:
    @switchCommand@

# Show prepared-update status using the configuration checkout's task
update-status host="":
    just --justfile ./justfile update-status "{{ host }}"

# Activate the prepared system using the configuration checkout's task
apply host="":
    just --justfile ./justfile apply "{{ host }}"
