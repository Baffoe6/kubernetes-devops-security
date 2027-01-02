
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
                sh 'mvn -B clean test'
            }

            post {
                always {
                    junit testResults: 'target/surefire-reports/*.xml',
                          allowEmptyResults: false
                }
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
            echo 'Unit tests and artifact build passed.'
        }

        failure {
            echo 'Pipeline failed. Review the console and test reports.'
        }
    }
}
