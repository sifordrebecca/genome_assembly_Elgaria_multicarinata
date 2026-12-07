#!/usr/bin/env bash

#SBATCH --job-name=elgaria_scaf_hic
#SBATCH --array=1-4
#SBATCH --cpus-per-task=48
#SBATCH --mem=128g
#SBATCH --time=72:00:00
#SBATCH --gres=lscratch:800
#SBATCH --output=hic_scaffold_%A_%a.out
#SBATCH --error=hic_scaffold_%A_%a.err
#SBATCH --mail-type=FAIL,END

# ============================================================
# 1. ACTIVATE ENVIRONMENT
#
# This is the activation method we confirmed works inside
# a Slurm batch job.
# ============================================================

#source /vf/users/sifordrl/conda/bin/activate \
 #   /vf/users/sifordrl/conda/envs/hifi_env

#echo "CONDA_PREFIX=$CONDA_PREFIX"

#which bwa-mem3
#which samtools

#bwa-mem3 version || true
#samtools --version | head -n 1
set -euo pipefail

module load bwa-mem3
module load samtools

echo "Using:"
which bwa-mem3
which samtools

bwa-mem3 version || true
samtools --version | head -n 1

# ============================================================
# 2. PROJECT PATHS
# ============================================================

PROJECT="/data/Wilson_Lab/projects/Group_Genome_Assembly/Elgaria_multicarinata"

YAHS_DIR="$PROJECT/scaffolding/yahs"
HIC_DIR="$PROJECT/dovetail"

# New directory for post-scaffolding Hi-C mapping
OUTBASE="$PROJECT/scaffolding/post_scaffold_mapping"

mkdir -p "$OUTBASE"


# ============================================================
# 3. ORIGINAL OMNI-C READS
#
# These are the same merged FASTQs used for the original
# contig-level mapping.
# ============================================================

HIC_R1="$HIC_DIR/Elgaria_dovetail_R1.fastq.gz"
HIC_R2="$HIC_DIR/Elgaria_dovetail_R2.fastq.gz"


# ============================================================
# 4. DEFINE THE FOUR SCAFFOLDED ASSEMBLIES
#
# Array task:
#
#   1 = Hap1 q0
#   2 = Hap1 q10
#   3 = Hap2 q0
#   4 = Hap2 q10
# ============================================================

case "$SLURM_ARRAY_TASK_ID" in

    1)
        HAP="hap1"
        Q="q0"
        FASTA="$YAHS_DIR/hap1/q0/hap1_q0_scaffolds_final.fa"
        ;;

    2)
        HAP="hap1"
        Q="q10"
        FASTA="$YAHS_DIR/hap1/q10/hap1_q10_scaffolds_final.fa"
        ;;

    3)
        HAP="hap2"
        Q="q0"
        FASTA="$YAHS_DIR/hap2/q0/hap2_q0_scaffolds_final.fa"
        ;;

    4)
        HAP="hap2"
        Q="q10"
        FASTA="$YAHS_DIR/hap2/q10/hap2_q10_scaffolds_final.fa"
        ;;

    *)
        echo "ERROR: unexpected array task: $SLURM_ARRAY_TASK_ID" >&2
        exit 1
        ;;

esac


# ============================================================
# 5. OUTPUT PATHS
# ============================================================

LABEL="${HAP}_${Q}"

OUTDIR="$OUTBASE/$HAP/$Q"
INDEX_DIR="$OUTDIR/index"

mkdir -p "$OUTDIR"
mkdir -p "$INDEX_DIR"

THREADS="${SLURM_CPUS_PER_TASK:-48}"

# samtools does not need all 48 threads
ST_THREADS=8


# ============================================================
# 6. CHECK INPUTS
# ============================================================

for FILE in "$FASTA" "$HIC_R1" "$HIC_R2"; do

    if [[ ! -s "$FILE" ]]; then
        echo "ERROR: missing or empty input:"
        echo "$FILE"
        exit 1
    fi

done


echo "============================================================"
echo "POST-SCAFFOLD Hi-C MAPPING"
echo
echo "Assembly: $LABEL"
echo "FASTA:    $FASTA"
echo "Hi-C R1:  $HIC_R1"
echo "Hi-C R2:  $HIC_R2"
echo "Output:   $OUTDIR"
echo "Started:  $(date)"
echo "============================================================"


# ============================================================
# 7. BUILD bwa-mem3 INDEX
#
# Each scaffolded FASTA gets its own bwa-mem3 index.
# Keep the index inside the corresponding output directory.
# ============================================================

IDX="$INDEX_DIR/${LABEL}.fa"

ln -sfn "$FASTA" "$IDX"

if [[ ! -f "${IDX}.index.done" || "$FASTA" -nt "${IDX}.index.done" ]]; then

    echo
    echo "Building bwa-mem3 index for $LABEL..."

    bwa-mem3 index "$IDX"

    samtools faidx "$IDX"

    touch "${IDX}.index.done"

else

    echo
    echo "Existing bwa-mem3 index found."
    echo "Skipping indexing."

fi


# ============================================================
# 8. LOCAL SCRATCH
#
# Raw and intermediate BAM data can be very large, so keep
# those files on node-local /lscratch.
# ============================================================

WORKDIR="/lscratch/${SLURM_JOB_ID}"

mkdir -p "$WORKDIR"

RAW_BAM="$WORKDIR/${LABEL}.raw.bam"


# ============================================================
# 9. MAP OMNI-C READS TO THE SCAFFOLDS
#
# -5SP is the same Hi-C mapping mode used for the original
# contig-level mapping:
#
#   -5 = 5'-most split alignment is primary
#   -S = skip mate rescue
#   -P = skip conventional paired-end pairing
#
# The difference now is simply that the reference sequence is
# the YaHS scaffold assembly instead of the hifiasm contigs.
# ============================================================

echo
echo "Mapping Omni-C reads to $LABEL scaffolds..."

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

echo "Mapping finished: $(date)"


# ============================================================
# 10. PROCESS ALIGNMENTS
#
# Same processing as the pre-YaHS mapping:
#
#   fixmate
#       ↓
#   coordinate sort
#       ↓
#   duplicate removal
#       ↓
#   filter unwanted alignment types
#       ↓
#   read-name sort
#
# The resulting BAM is suitable for downstream Hi-C
# contact-map generation.
# ============================================================

FINAL_BAM="$OUTDIR/${LABEL}.bwa-mem3.hic.bam"

MARKDUP_STATS="$OUTDIR/${LABEL}.markdup_stats.txt"

echo
echo "Processing alignments..."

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
        -T "$WORKDIR/${LABEL}.coord" \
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
        -T "$WORKDIR/${LABEL}.name" \
        -O bam \
        -o "${FINAL_BAM}.tmp" \
        -

mv "${FINAL_BAM}.tmp" "$FINAL_BAM"


# ============================================================
# 11. FILTER DESCRIPTION
#
# -F 0x904 removes:
#
#   0x004 = unmapped
#   0x100 = secondary
#   0x800 = supplementary
#
# Duplicates have already been removed by markdup -r.
#
# No MAPQ filter is permanently applied here.
# ============================================================


# ============================================================
# 12. MAPPING QC
# ============================================================

echo
echo "Generating flagstat..."

samtools flagstat \
    -@ "$ST_THREADS" \
    "$FINAL_BAM" \
    > "$OUTDIR/${LABEL}.flagstat.txt"

samtools quickcheck "$FINAL_BAM"


# ============================================================
# 13. FINISHED
# ============================================================

echo
echo "============================================================"
echo "$LABEL COMPLETE"
echo
echo "Final post-scaffolding Hi-C BAM:"
echo "$FINAL_BAM"
echo
echo "Mapping QC:"
echo "$OUTDIR/${LABEL}.flagstat.txt"
echo
echo "Duplicate statistics:"
echo "$MARKDUP_STATS"
echo
echo "Finished: $(date)"
echo "============================================================"
