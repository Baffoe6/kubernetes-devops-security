pipeline {
    agent any

    triggers {
        githubPush()
    }

    options {
        skipStagesAfterUnstable()
    }

    stages {
        stage('Unit Testing') {
            steps {
                sh '''
                    mvn -B clean \
                    org.jacoco:jacoco-maven-plugin:0.8.16:prepare-agent \
                    test
                '''
            }

            post {
                always {
                    junit testResults: 'target/surefire-reports/*.xml',
                          allowEmptyResults: false
                }
            }
        }

        stage('Code Coverage') {
            steps {
                sh 'mvn -B org.jacoco:jacoco-maven-plugin:0.8.16:report'

                recordCoverage(
                    tools: [[
                        parser: 'JACOCO',
                        pattern: 'target/site/jacoco/jacoco.xml'
                    ]],
                    failOnError: true
                )

                archiveArtifacts artifacts: 'target/site/jacoco/**'
            }
        }

        stage('Build Artifact') {
            steps {
                sh 'mvn -B package -DskipTests=true'

                archiveArtifacts artifacts: 'target/*.jar',
                                 fingerprint: true
            }
        }
    }

    post {
        success {
            echo 'Unit testing, code coverage and artifact build passed.'
        }

        failure {
            echo 'Pipeline failed. Review the reports and console output.'
        }
    }
}