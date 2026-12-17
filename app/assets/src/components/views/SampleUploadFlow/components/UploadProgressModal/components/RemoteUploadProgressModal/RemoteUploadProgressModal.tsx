import {
  ChecksumAlgorithm,
  PutObjectCommandInput,
  S3Client,
} from "@aws-sdk/client-s3";
import cx from "classnames";
import { find, get, map, pick, take } from "lodash/fp";
import React, { useCallback, useEffect, useState } from "react";
import {
  bulkUploadBasespace,
  bulkUploadRemote,
  getUploadCredentials,
} from "~/api/upload";
import { TaxonOption } from "~/components/common/filters/types";
import PrimaryButton from "~/components/ui/controls/buttons/PrimaryButton";
import { logError } from "~/components/utils/logUtil";
import { SAMPLE_UPLOAD_CONCURRENCY } from "~/components/views/SampleUploadFlow/components/UploadProgressModal/components/LocalUploadProgressModal/LocalUploadProgressModal";
import { ResumableUpload } from "~/components/views/SampleUploadFlow/components/UploadProgressModal/resumableUpload";
import {
  BulkUploadWithMetadata,
  PathToFile,
  SampleForUpload,
} from "~/components/views/SampleUploadFlow/components/UploadProgressModal/types";
import {
  inputFileS3Tags,
  s3TagsToUrlParams,
} from "~/components/views/SampleUploadFlow/utils";
import { MetadataBasic, Project, SampleFromApi } from "~/interface/shared";
import Modal from "~ui/containers/Modal";
import { UploadWorkflows } from "../../../../constants";
import { RefSeqAccessionDataType } from "../../../UploadSampleStep/types";
import cs from "../../upload_progress_modal.scss";
import {
  addAdditionalInputFilesToSamples,
  addFlagsToSamples,
  redirectToProject,
} from "../../upload_progress_utils";
import { userFacingUploadErrors } from "../../uploadErrorMessages";
import { UploadErrorMessages } from "../UploadErrorMessages";
import { RemoteUploadModalHeader } from "./components/RemoteUploadModalHeader";

const BASESPACE_SAMPLE_FIELDS = [
  "name",
  "project_id",
  "host_genome_id",
  "basespace_access_token",
  "basespace_dataset_id",
];

const NUM_FAILED_SAMPLES_TO_DISPLAY = 3;

interface RemoteUploadProgressModalProps {
  // CZID-975 -- user-selected pipeline versions keyed by workflow; a workflow absent from the map
  // uses the project default. One upload can run several workflows, so a single value would
  // apply e.g. an AMR choice to the mNGS run.
  workflowVersions?: Record<string, string>;
  adminOptions: Record<string, string>;
  bedFile: File | null;
  clearlabs: boolean;
  medakaModel: string | null;
  metadata?: MetadataBasic;
  onUploadComplete: $TSFixMeFunction;
  project: Project;
  refSeqAccession: RefSeqAccessionDataType | null;
  refSeqFile: File | null;
  refSeqTaxon: TaxonOption | null;
  samples: SampleFromApi[] | null;
  skipSampleProcessing: boolean;
  technology: string | null;
  uploadType: string;
  useStepFunctionPipeline: boolean;
  wetlabProtocol: string | null;
  workflows: Set<UploadWorkflows>;
}

export const RemoteUploadProgressModal = ({
  workflowVersions,
  adminOptions,
  bedFile,
  clearlabs,
  technology,
  medakaModel,
  metadata,
  onUploadComplete,
  project,
  refSeqAccession,
  refSeqFile,
  refSeqTaxon,
  samples,
  skipSampleProcessing,
  uploadType,
  useStepFunctionPipeline,
  wetlabProtocol,
  workflows,
}: RemoteUploadProgressModalProps) => {
  const [uploadComplete, setUploadComplete] = useState(false);
  const [samplesToUpload, setSamplesToUpload] = useState([]);
  const [failedSampleNames, setFailedSampleNames] = useState([]);
  // Why the server refused to create samples (e.g. the weekly upload limit), shown above the list.
  const [createSamplesErrors, setCreateSamplesErrors] = useState<string[]>([]);

  const uploadSamples = useCallback(async (samples: SampleForUpload[]) => {
    // Note that unlike LocalUploadProgressModal, we don't track the progress of the uploads.
    const uploadOneSample = async (sample: SampleForUpload) => {
      try {
        // Get the credentials for the sample
        const s3ClientForSample = await getS3Client(sample);

        await Promise.all(
          (sample?.input_files || []).map(async (inputFile: PathToFile) => {
            // Upload the additional input files to s3
            // The sample FASTQS from Basespace or S3 will be uploaded by the backend.
            if (inputFile.file_to_upload) {
              await uploadInputFileToS3(sample, inputFile, s3ClientForSample);
            }
          }),
        );
      } catch (e) {
        logError({
          level: "error",
          exception: e,
          message:
            "UploadProgressModal: Upload error to s3 occurred for additional input file of remote sample",
          details: {
            sample,
          },
        });
      }
    };

    // SMP-1896: bound how many samples fetch credentials / upload at once. getS3Client is one
    // upload_credentials -> STS AssumeRoleWithWebIdentity call per sample; the previous Promise.all
    // over every sample fired the whole batch's credential requests at once (293 in the incident)
    // and stampeded STS into throttling. A small fixed worker pool -- the same queue/worker pattern
    // LocalUploadProgressModal uses, bounded by the shared SAMPLE_UPLOAD_CONCURRENCY -- staggers
    // them. uploadOneSample swallows its own errors, so one bad sample never stalls the pool.
    const queue = [...samples];
    const runNextSample = async (): Promise<void> => {
      while (queue.length > 0) {
        const sample = queue.shift();
        if (!sample) return;
        await uploadOneSample(sample);
      }
    };
    await Promise.all(
      Array.from(
        { length: Math.min(SAMPLE_UPLOAD_CONCURRENCY, samples.length) },
        () => runNextSample(),
      ),
    );
  }, []);

  const initiateRemoteUpload = useCallback(async () => {
    let bulkUploadFn;
    let bulkUploadFnName;
    let samplesToFlag;

    if (uploadType === "remote") {
      bulkUploadFn = bulkUploadRemote;
      bulkUploadFnName = "bulkUploadRemote";
      samplesToFlag = samples;
    } else if (uploadType === "basespace") {
      bulkUploadFn = bulkUploadBasespace;
      bulkUploadFnName = "bulkUploadBasespace";
      samplesToFlag = map(pick(BASESPACE_SAMPLE_FIELDS), samples);
    } else {
      logError({
        level: "error",
        message: `Invalid upload type '${uploadType}' for remote upload modal`,
      });
    }

    const samplesWithFlags = addFlagsToSamples({
      adminOptions,
      bedFileName: bedFile?.name,
      clearlabs,
      medakaModel,
      useStepFunctionPipeline,
      refSeqAccession,
      refSeqFileName: refSeqFile?.name,
      refSeqTaxon,
      samples: samplesToFlag,
      skipSampleProcessing,
      technology,
      workflows,
      wetlabProtocol,
      workflowVersions,
    });

    const includeAdditionalInputFiles = bedFile || refSeqFile;
    if (includeAdditionalInputFiles) {
      addAdditionalInputFilesToSamples({
        samples: samplesWithFlags,
        bedFile,
        refSeqFile,
      });
    }

    // @ts-expect-error CZID-8698 expect strictNullCheck error: error TS2345
    setSamplesToUpload(samplesWithFlags);

    let response: BulkUploadWithMetadata;
    try {
      response = await bulkUploadFn({
        samples: samplesWithFlags,
        metadata,
      });
      if (includeAdditionalInputFiles) {
        // The samples created from the network response (response.samples) contain information about the sample itself (metadata),
        // but do not contain the files that need to be upload to S3.
        // We need to fetch the files from samplesWithFlags and copy them over to response.samples
        response.samples.forEach(createdSample => {
          const filesToUpload = get(
            "files",
            find({ name: createdSample.name }, samplesWithFlags),
          );
          createdSample.input_files?.forEach(
            inputFile =>
              (inputFile.file_to_upload = filesToUpload[inputFile.source!]),
          );
        });
        await uploadSamples(response.samples);
      }
    } catch (error) {
      logError({
        level: "error",
        exception: error,
        message: `UploadProgressModal: ${bulkUploadFnName} error`,
      });

      setUploadComplete(true);
      // @ts-expect-error CZID-8698 expect strictNullCheck error: error TS2345
      setFailedSampleNames(map("name", samples));
      return;
    }

    setUploadComplete(true);
    // @ts-expect-error CZID-8698 expect strictNullCheck error: error TS2345
    setFailedSampleNames(response.errored_sample_names || []);
    setCreateSamplesErrors(userFacingUploadErrors(response.errors));

    onUploadComplete();
  }, [
    adminOptions,
    bedFile,
    clearlabs,
    medakaModel,
    metadata,
    onUploadComplete,
    refSeqAccession,
    refSeqFile,
    refSeqTaxon,
    samples,
    skipSampleProcessing,
    technology,
    uploadSamples,
    uploadType,
    useStepFunctionPipeline,
    wetlabProtocol,
    workflows,
    // CZID-975: without this the callback closes over a stale selection and the upload would send
    // the version the user had chosen at first render, not the one they actually submitted.
    workflowVersions,
  ]);

  useEffect(() => {
    initiateRemoteUpload();
  }, [initiateRemoteUpload]);

  const getS3Client = async (sample: $TSFixMe) => {
    const credentials = await getUploadCredentials(sample.id);
    const {
      access_key_id: accessKeyId,
      aws_region: region,
      expiration,
      secret_access_key: secretAccessKey,
      session_token: sessionToken,
    } = credentials;

    return new S3Client({
      region,
      credentials: {
        accessKeyId,
        secretAccessKey,
        sessionToken,
        // The backend returns expiration as an ISO string; the AWS SDK v3 credential
        // provider requires a Date (it calls expiration.getTime()).
        expiration: expiration ? new Date(expiration) : undefined,
      },
      useAccelerateEndpoint: true,
      // Only attach the checksum we explicitly request (SHA256 per part); don't let newer SDK
      // versions auto-inject a default CRC32 request checksum, which can break accelerate/CORS PUTs.
      requestChecksumCalculation: "WHEN_REQUIRED",
      responseChecksumValidation: "WHEN_REQUIRED",
    });
  };

  const uploadInputFileToS3 = async (
    sample: SampleForUpload,
    inputFile: PathToFile,
    s3Client: S3Client,
  ) => {
    const {
      file_to_upload: body,
      s3_bucket: s3Bucket,
      s3_file_path: s3Key,
    } = inputFile;

    const uploadParams: PutObjectCommandInput = {
      Bucket: s3Bucket,
      Key: s3Key,
      Body: body,
      ChecksumAlgorithm: ChecksumAlgorithm.SHA256,
      Tagging: s3TagsToUrlParams(inputFileS3Tags(sample.id)),
    };

    const fileUpload = new ResumableUpload({
      client: s3Client,
      params: uploadParams,
    });

    await fileUpload.done();
  };

  const renderViewProjectButton = () => {
    if (project) {
      const buttonCallback = () => redirectToProject(project.id);
      return <PrimaryButton text="Go to Project" onClick={buttonCallback} />;
    }
    return null;
  };

  return (
    <Modal
      open
      tall
      narrow
      className={cx(
        cs.uploadProgressModal,
        uploadComplete && cs.uploadComplete,
      )}
    >
      <div className={cs.header}>
        <RemoteUploadModalHeader
          isUploadComplete={uploadComplete}
          nFailedSamples={failedSampleNames.length}
          nSamples={samplesToUpload.length}
          projectName={project.name}
          uploadType={uploadType}
        />
      </div>
      <UploadErrorMessages messages={createSamplesErrors} />
      {failedSampleNames.length > 0 && (
        <div className={cs.failedSamples}>
          Failed samples:{" "}
          {take(NUM_FAILED_SAMPLES_TO_DISPLAY, failedSampleNames).join(", ")}
          {failedSampleNames.length > NUM_FAILED_SAMPLES_TO_DISPLAY && (
            <span>
              ,&nbsp;and{" "}
              {failedSampleNames.length - NUM_FAILED_SAMPLES_TO_DISPLAY} more.
            </span>
          )}
        </div>
      )}
      {uploadComplete && (
        <div className={cs.footer}>{renderViewProjectButton()}</div>
      )}
    </Modal>
  );
};
