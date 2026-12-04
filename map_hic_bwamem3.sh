#!/usr/bin/env bash

#SBATCH --job-name=elgaria_hic_map
#SBATCH --array=1-2
#SBATCH --cpus-per-task=48
#SBATCH --mem=128g
#SBATCH --time=72:00:00
#SBATCH --gres=lscratch:800
#SBATCH --output=hic_map_%A_%a.out
#SBATCH --error=hic_map_%A_%a.err
#SBATCH --mail-type=FAIL,END

set -euo pipefail


# ============================================================
# 1. LOAD SOFTWARE
# ============================================================

module load bwa-mem3
module load samtools


# ============================================================
# 2. PROJECT PATHS
# ============================================================

PROJECT="/data/Wilson_Lab/projects/Group_Genome_Assembly/Elgaria_multicarinata"

ASSEMBLY_DIR="$PROJECT/assembly"
HIC_DIR="$PROJECT/dovetail"

# Persistent output directory
OUTBASE="$PROJECT/scaffolding/hic_mapping"

mkdir -p "$OUTBASE"


# ============================================================
# 3. Hi-C / OMNI-C READS
#
# These are your merged R1 and R2 files containing both
# Dovetail/Omni-C sequencing runs.
# ============================================================

HIC_R1="$HIC_DIR/Elgaria_dovetail_R1.fastq.gz"
HIC_R2="$HIC_DIR/Elgaria_dovetail_R2.fastq.gz"


# ============================================================
# 4. SELECT HAPLOTYPE
#
# Slurm array task:
#   1 = Hap1
#   2 = Hap2
#
# Each haplotype is mapped independently.
# ============================================================

HAP="$SLURM_ARRAY_TASK_ID"

if [[ "$HAP" == "1" ]]; then

    HAPNAME="hap1"
    FASTA="$ASSEMBLY_DIR/Elgaria_11-03-26.asm.hic.hap1.p_ctg.fa"

elif [[ "$HAP" == "2" ]]; then

    HAPNAME="hap2"
    FASTA="$ASSEMBLY_DIR/Elgaria_11-03-26.asm.hic.hap2.p_ctg.fa"

else

    echo "ERROR: unexpected SLURM_ARRAY_TASK_ID: $HAP" >&2
    exit 1

fi


# ============================================================
# 5. OUTPUT DIRECTORIES
# ============================================================

OUTDIR="$OUTBASE/$HAPNAME"
INDEX_DIR="$OUTDIR/index"

mkdir -p "$OUTDIR"
mkdir -p "$INDEX_DIR"

THREADS="${SLURM_CPUS_PER_TASK:-48}"

# samtools does not need all 48 CPUs
ST_THREADS=8


# ============================================================
# 6. CHECK INPUT FILES
# ============================================================

for FILE in "$FASTA" "$HIC_R1" "$HIC_R2"; do

    if [[ ! -s "$FILE" ]]; then
        echo "ERROR: input file missing or empty:"
        echo "$FILE"
        exit 1
    fi

done


echo "============================================================"
echo "Hi-C mapping for $HAPNAME"
echo
echo "Assembly: $FASTA"
echo "Hi-C R1:  $HIC_R1"
echo "Hi-C R2:  $HIC_R2"
echo "Threads:   $THREADS"
echo "Node:      $(hostname)"
echo "Started:   $(date)"
echo "============================================================"


# ============================================================
# 7. BUILD bwa-mem3 INDEX
#
# The index is kept in the output directory rather than
# alongside the original hifiasm FASTA.
#
# We make a symbolic link to the actual assembly and index
# that link.
# ============================================================

IDX="$INDEX_DIR/${HAPNAME}.fa"

ln -sfn "$FASTA" "$IDX"

# Use a simple marker so the index does not need to be rebuilt
# if the job is rerun.
if [[ ! -f "${IDX}.index.done" || "$FASTA" -nt "${IDX}.index.done" ]]; then

    echo
    echo "Building bwa-mem3 index..."

    bwa-mem3 index "$IDX"

    touch "${IDX}.index.done"

else

    echo
    echo "Existing bwa-mem3 index found."
    echo "Skipping indexing."

fi


# ============================================================
# 8. LOCAL SCRATCH
#
# Mapping hundreds of millions of Hi-C reads produces very
# large temporary BAM files.
#
# Put intermediate files on /lscratch rather than the shared
# project filesystem.
# ============================================================

WORKDIR="/lscratch/${SLURM_JOB_ID}"

mkdir -p "$WORKDIR"

RAW_BAM="$WORKDIR/${HAPNAME}.raw.bam"


# ============================================================
# 9. MAP Hi-C / OMNI-C READS WITH bwa-mem3
#
# -5SP is the standard Hi-C bwa-mem mode:
#
#   -5 = use the 5'-most alignment as primary for split reads
#   -S = skip mate rescue
#   -P = skip conventional paired-end pairing
#
# Hi-C mates are NOT normal short-insert paired-end reads.
# They may originate very far apart on the same chromosome,
# or even on different chromosomes.
#
# bwa-mem3's --hic option is equivalent to -5SP.
#
# We keep the classic -5SP spelling here because it matches
# Juicer / Arima / your friend's workflow.
# ============================================================

echo
echo "Mapping Omni-C reads to $HAPNAME..."

bwa-mem3 mem \
    -5SP \
    -t "$THREADS" \
    "$IDX" \
    "$HIC_R1" \
    "$HIC_R2" \
    | samtools view \
        -@ "$ST_THREADS" \
        -b \
        -1 \
        -o "$RAW_BAM" \
        -

echo "Mapping completed: $(date)"


# ============================================================
# 10. PREPARE ALIGNMENTS FOR DUPLICATE REMOVAL
#
# samtools markdup requires mate information.
#
# The required sequence is:
#
# name-related input
#       ↓
# fixmate
#       ↓
# coordinate sort
#       ↓
# markdup
#
# We stream these operations so we do not permanently write
# several enormous BAM intermediates.
# ============================================================

FINAL_BAM="$OUTDIR/${HAPNAME}.bwa-mem3.hic.bam"
MARKDUP_STATS="$OUTDIR/${HAPNAME}.markdup_stats.txt"

echo
echo "Adding mate information, sorting, and removing duplicates..."

samtools fixmate \
    -@ "$ST_THREADS" \
    -m \
    -u \
    "$RAW_BAM" \
    - \
    | samtools sort \
        -@ "$ST_THREADS" \
        -m 4G \
        -u \
        -T "$WORKDIR/${HAPNAME}.coord" \
        - \
    | samtools markdup \
        -@ "$ST_THREADS" \
        -r \
        -s \
        -f "$MARKDUP_STATS" \
        -u \
        - \
        - \
    | samtools view \
        -u \
        -F 0x904 \
        - \
    | samtools sort \
        -n \
        -@ "$ST_THREADS" \
        -m 4G \
        -T "$WORKDIR/${HAPNAME}.name" \
        -O bam \
        -o "${FINAL_BAM}.tmp" \
        -

mv "${FINAL_BAM}.tmp" "$FINAL_BAM"


# ============================================================
# 11. WHAT DID THE FILTER REMOVE?
#
# -F 0x904 removes:
#
#   0x004 = unmapped alignments
#   0x100 = secondary alignments
#   0x800 = supplementary alignments
#
# YaHS recommends removing these records, as well as
# PCR/optical duplicates, before scaffolding.
#
# NOTE:
# We deliberately DO NOT filter by MAPQ here.
#
# Because the final BAM is sorted by read name, YaHS can apply
# its own mapping-quality threshold later, e.g.:
#
#     yahs -q 10 ...
# ============================================================


# ============================================================
# 12. GENERATE MAPPING QC
# ============================================================

echo
echo "Generating mapping statistics..."

samtools flagstat \
    -@ "$ST_THREADS" \
    "$FINAL_BAM" \
    > "$OUTDIR/${HAPNAME}.flagstat.txt"


# ============================================================
# 13. CHECK THAT FINAL BAM IS NAME-SORTED
#
# YaHS works best with read-name-sorted BAM input.
# ============================================================

samtools quickcheck "$FINAL_BAM"

echo
echo "============================================================"
echo "$HAPNAME COMPLETE"
echo
echo "YaHS-ready BAM:"
echo "$FINAL_BAM"
echo
echo "Duplicate statistics:"
echo "$MARKDUP_STATS"
echo
echo "Mapping statistics:"
echo "$OUTDIR/${HAPNAME}.flagstat.txt"
echo
echo "Finished: $(date)"
echo "============================================================"
