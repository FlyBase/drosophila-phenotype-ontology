## Customize Makefile settings for dpo
##
## If you need to customize your Makefile, make
## changes here rather than in the main Makefile

tmp/all_patternised_classes.txt:
	$(ROBOT) query --use-graphs false -f csv -i $(PATTERNDIR)/definitions.owl --query ../sparql/dpo-equivalent-classes.sparql $@.tmp
	cat $@.tmp | sort | uniq >  $@ && rm -f $@.tmp

tmp/all_defined_classes.txt: $(SRC)
	$(ROBOT) query --use-graphs false -f csv -i $< --query ../sparql/dpo-equivalent-classes.sparql $@.tmp
	cat $@.tmp | sort | uniq >  $@ && rm -f $@.tmp

tmp/remaining_classes.txt: tmp/all_patternised_classes.txt tmp/all_defined_classes.txt
	comm -13 $^ > $@

tmp/remaining_definitions.owl: $(SRC) tmp/remaining_classes.txt
	$(ROBOT) filter -i $< -T tmp/remaining_classes.txt --axioms "equivalent annotation" --trim false -o $@

# temporary workaround to strip assertion of rdf:type as an AP from ENVO - https://github.com/EnvironmentOntology/envo/issues/1646
ifeq ($(MIR),true)
$(MIRRORDIR)/envo.owl: download-mirror-envo
	if [ -f $(TMPDIR)/download-mirror-envo.owl ]; then \
		$(ROBOT) remove -i $(TMPDIR)/download-mirror-envo.owl --select complement \
		  --drop-axiom-annotations rdf:type \
		  remove --term rdf:type --select annotation-properties \
		  convert --format ofn -o $@ ; fi
endif

##########################
##### Pattern labels #####
##########################

# all filenames for pattern tsvs
ALL_DOSDP_TSVs = $(wildcard $(PATTERNDIR)/data/default/*.tsv)

$(TMPDIR)/$(ONT)-merged.db: $(SRC)
	$(ROBOT) merge -i $< -o $(TMPDIR)/$(ONT)-merged.owl
	semsql make $@

update_pattern_labels: $(TMPDIR)/$(ONT)-merged.db
	wget -O $(SCRIPTSDIR)/update_term_labels_in_file.py https://raw.githubusercontent.com/FlyBase/flybase-ontology-scripts/master/update_term_labels_in_file/src/update_term_labels_in_file.py
	for file in $(ALL_DOSDP_TSVs) ; do \
    python3 $(SCRIPTSDIR)/update_term_labels_in_file.py -f $$file -i auto -c $< ; \
	done

# Skip pattern validation (doesn't allow ' ' as sep in lethal stage pattern)
# and don't make pattern.owl
# Note that patterns don't work with latest ODK yet - use dev
$(TMPDIR)/stamp-pattern-schema-checks:
	touch $@

$(PATTERNDIR)/pattern.owl:
	touch $@

##################################
##### Custom mirroring rules #####
##################################

# FBdv defines "shorthands" for some RO relations, which leads to
# "duplicate label" violations. In theory we could use 'make_base' to
# automatically get rid of those duplicated labels, but doing so has the
# the side-effect of removing the "Transitive" characteristic on
# FBdv:0018001, which in turn prevents the correct classification of
# lethal terms.
# So here, we take a softer approach, in which we simply remove from
# FBdv's base the annotations on the RO relations for which we have
# defined shorthands.
# (Whether it is a good idea to have those shorthands defined in FBdv
#  in the first place is another question.)
ifeq ($(MIR),true)
$(MIRRORDIR)/fbdv.owl: download-mirror-fbdv
	if [ -f $(TMPDIR)/download-mirror-fbdv.owl ]; then \
		$(ROBOT) remove -i $(TMPDIR)/download-mirror-fbdv.owl \
		  --term RO:0002087 --term RO:0002090 \
		  --term RO:0002092 --axioms annotation \
		  convert --format ofn -o $@ ; fi
endif


#######################################################
##### Code for removing patternised classes ###########
#######################################################

patternised_classes.txt: .FORCE
	$(ROBOT) query -f csv -i ../patterns/definitions.owl --query ../sparql/dpo_terms.sparql $@
	sed -i 's/http[:][/][/]purl.obolibrary.org[/]obo[/]//g' $@
	sed -i '/^[^F]/d' $@

remove_patternised_classes: $(SRC) patternised_classes.txt
	sed -i -r "/^EquivalentClasses[(].*($(shell cat patternised_classes.txt | xargs | sed -e 's/ /\|/g'))/d" $<

######################################################
### Overwriting some default artefacts ###
######################################################

# We want the OBO release to be based on the simple release. It needs to be annotated however in the way map releases (fbbt.owl) are annotated.
$(ONT).obo: $(ONT)-simple.owl
	$(ROBOT)  annotate --input $< \
		           --ontology-iri $(URIBASE)/$@ \
		           --version-iri $(ONTBASE)/releases/$(TODAY) \
		  convert --check false -f obo $(OBO_FORMAT_OPTIONS) -o $@

############################################################
### Code for generating class hierarchy for lethal terms ###
############################################################

LETHAL_TABLE = ../patterns/data/default/dpoIncreasedMortality.tsv

# build_lethal_hierarchy.py computes the inferred lethal-term hierarchy
# from the table + FBdv stage graph (substage_of + RO precedes family),
# plus two hardcoded parent links (FBcv:0001347 on top-level terms,
# FBcv:0000349 on FBcv:0000350) — see script docstring.
#
# The stage/precedes data is read from the FBdv and RO mirror files. Those are
# upstream of the import seed, so the lethal component can be a normal input to
# the edit file (and thus to the seed) without creating the cycle
#   seed.txt -> pre_seed.txt -> SRCMERGED -> lethal_class_hierarchy.owl
#            -> merged_import.owl -> seed.txt
# that arises if the component is instead derived from merged_import.owl.
#
# This rule is only defined when MIR=true (mirrors are being built, e.g. a full
# release). When MIR=false (e.g. CI, which runs MIR=false and has no mirror
# files) the generic ODK component rule takes over and the committed
# components/lethal_class_hierarchy.owl is used as-is. The component is thus
# regenerated during mirror-building releases and committed — the normal ODK
# component lifecycle.
ifeq ($(MIR),true)
# Mirrors are OWL Functional Syntax since ODK 1.7; build_lethal_hierarchy.py
# reads them with pronto and rdflib, which need RDF/XML.
$(TMPDIR)/lethal-mirror-%.owl: $(MIRRORDIR)/%.owl | $(TMPDIR)
	$(ROBOT) convert -i $< --format owl -o $@

$(COMPONENTSDIR)/lethal_class_hierarchy.owl: $(LETHAL_TABLE) $(TMPDIR)/lethal-mirror-fbdv.owl $(TMPDIR)/lethal-mirror-ro.owl ../scripts/build_lethal_hierarchy.py
	python3 ../scripts/build_lethal_hierarchy.py $(LETHAL_TABLE) $(TMPDIR)/lethal-mirror-fbdv.owl $(TMPDIR)/lethal-mirror-ro.owl $(TMPDIR)/lethal_class_hierarchy_template.tsv &&\
	$(ROBOT) template --template $(TMPDIR)/lethal_class_hierarchy_template.tsv \
		--ontology-iri $(ONTBASE)/$@ --output $@ &&\
	rm $(TMPDIR)/lethal_class_hierarchy_template.tsv
endif

######################################################
### Code for generating additional FlyBase reports ###
######################################################

FLYBASE_REPORTS = reports/obo_qc_dpo.obo.txt reports/obo_qc_dpo.owl.txt reports/obo_track_new_simple.txt reports/robot_simple_diff.txt reports/onto_metrics_calc.txt reports/chado_load_check_simple.txt

.PHONY: flybase_reports
flybase_reports: $(FLYBASE_REPORTS)

.PHONY: all_reports
all_reports: custom_reports robot_reports flybase_reports

.PHONY: release_reports
release_reports: robot_reports flybase_reports

SIMPLE_PURL = http://purl.obolibrary.org/obo/dpo/dpo-simple.obo
LAST_DEPLOYED_SIMPLE=tmp/$(ONT)-simple-last.obo

$(LAST_DEPLOYED_SIMPLE):
	wget -O $@ $(SIMPLE_PURL)

obo_model=https://raw.githubusercontent.com/FlyBase/flybase-controlled-vocabulary/master/external_tools/perl_modules/releases/OboModel.pm
flybase_script_base=https://raw.githubusercontent.com/FlyBase/drosophila-anatomy-developmental-ontology/master/tools/release_and_checking_scripts/releases/
onto_metrics_calc=$(flybase_script_base)onto_metrics_calc.pl
chado_load_checks=$(flybase_script_base)chado_load_checks.pl
obo_track_new=$(flybase_script_base)obo_track_new.pl
auto_def_sub=$(flybase_script_base)auto_def_sub.pl

export PERL5LIB := ${realpath ../scripts}

install_flybase_scripts:
	wget -O ../scripts/OboModel.pm $(obo_model)
	wget -O ../scripts/onto_metrics_calc.pl $(onto_metrics_calc) && chmod +x ../scripts/onto_metrics_calc.pl
	wget -O ../scripts/chado_load_checks.pl $(chado_load_checks) && chmod +x ../scripts/chado_load_checks.pl
	wget -O ../scripts/obo_track_new.pl $(obo_track_new) && chmod +x ../scripts/obo_track_new.pl
	wget -O ../scripts/auto_def_sub.pl $(auto_def_sub) && chmod +x ../scripts/auto_def_sub.pl

reports/obo_track_new_simple.txt: $(LAST_DEPLOYED_SIMPLE) install_flybase_scripts $(ONT)-simple.obo
	echo "Comparing with: "$(SIMPLE_PURL) && ../scripts/obo_track_new.pl $(LAST_DEPLOYED_SIMPLE) $(ONT)-simple.obo > $@

reports/robot_simple_diff.txt: $(ONT)-simple.obo $(LAST_DEPLOYED_SIMPLE)
	$(ROBOT) diff --left $(ONT)-simple.obo --right $(LAST_DEPLOYED_SIMPLE) --output $@

reports/onto_metrics_calc.txt: $(ONT)-simple.obo install_flybase_scripts
	../scripts/onto_metrics_calc.pl 'phenotypic_class' $(ONT)-simple.obo > $@

reports/chado_load_check_simple.txt: $(ONT)-simple.obo install_flybase_scripts
	../scripts/chado_load_checks.pl $(ONT)-simple.obo > $@

reports/obo_qc_%.obo.txt:
	$(ROBOT) report -i $*.obo --profile qc-profile.txt --fail-on ERROR --print 5 -o $@

reports/obo_qc_%.owl.txt:
	$(ROBOT) report -i $*.owl --profile qc-profile.txt --fail-on ERROR --print 5 -o $@

#####################################################################################
### Regenerate placeholder definitions                                            ###
#####################################################################################
# There are two types of definitions that FB ontologies use: "." (DOT-) definitions are those for which the formal
# definition is translated into a human readable definitions (not used in dpo). "$sub_" (SUB-) definitions are those that have
# special placeholder string to substitute in definitions from external ontologies, mostly GO
# dpo only uses SUB definitions - to use DOT, copy code and sparql from FBcv.

$(EDIT_PREPROCESSED): $(SRC) all_robot_plugins
	$(ROBOT) flybase:rewrite-def -i $< --sub-definitions --filter-prefix FBcv -o $@
